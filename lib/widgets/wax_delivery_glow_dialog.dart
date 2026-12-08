import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../models/time_capsule_model.dart';
import '../services/haptics_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import 'app_responsive_stage.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';
import 'wax_envelope_reveal_dialog.dart';

/// 柔光光雾封蜡投递确认卡的阶段状态。
enum WaxDeliveryGlowPhase {
  /// 待核对态：清晰展示投递明细与双操作钮，无遮挡。
  review,

  /// 投递过渡态：明细区叠加香槟粉金柔雾微光与「正在封蜡加密投递…」轻提示。
  delivering,

  /// 送达完成态：微光柔和定格并切换「已安全封存送达」轻提示。
  delivered,
}

/// 封蜡投递确认卡单行明细项。
@immutable
class WaxDeliveryDetailRow {
  const WaxDeliveryDetailRow({
    required this.label,
    required this.value,
    this.monoValue = false,
  });

  final String label;
  final String value;
  final bool monoValue;
}

/// 弹出「柔光光雾封蜡投递确认卡（`transfer-glow`）」：
/// - 仅在用户触发封蜡寄出 / 导出时浮现，平时 0 常驻、绝不遮挡任何照片；
/// - 手机居中圆角浮卡（左右留白 `20dp`），平板居中限宽 `440dp`；
/// - 确认后明细区叠加纯 `CustomPainter` 香槟粉金柔雾微光（0 `BackdropFilter`、0 实时高斯模糊）
///   与两段轻提示（「正在封蜡加密投递…」→「已安全封存送达」），总过渡时长严控 `<= 0.9s`；
/// - 返回 `true` 表示确认投递完成，`false` 表示取消或中止。
Future<bool> showWaxDeliveryGlowDialog(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  String title = '确认封蜡投递',
  String subtitle = '加密封存后将送达伴侣的同框信箱',
  String heroLabel = '时光胶囊启封日',
  required String heroValue,
  String? heroSubValue,
  WaxSealStyle sealStyle = WaxSealStyle.amberHearts,
  required List<WaxDeliveryDetailRow> details,
  String cancelLabel = '再检查一下',
  String confirmLabel = '确认封蜡寄出',
  String deliveringHint = '正在封蜡加密投递…',
  String deliveredHint = '已安全封存送达',
  String failureHint = '封蜡投递未完成，请检查后重试',
  bool dismissOnFailure = true,
  Duration deliveryDuration = WaxDeliveryGlowDialog.defaultDeliveryDuration,
  bool autoConfirm = false,
  Future<bool> Function()? onConfirm,
  bool barrierDismissible = true,
  bool useRootNavigator = false,
}) async {
  final bool reduceMotion = AppMotion.reduceMotionOf(context);
  final Color barrierColor = theme.pack.opticalShadowInk.withValues(
    alpha: theme.isLight ? 0.30 : 0.50,
  );
  final bool? result = await showGeneralDialog<bool>(
    context: context,
    useRootNavigator: useRootNavigator,
    barrierDismissible: barrierDismissible && !autoConfirm,
    barrierLabel: title,
    barrierColor: barrierColor,
    transitionDuration: reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 180),
    pageBuilder: (dialogCtx, _, _) {
      return WaxDeliveryGlowDialog(
        theme: theme,
        title: title,
        subtitle: subtitle,
        heroLabel: heroLabel,
        heroValue: heroValue,
        heroSubValue: heroSubValue,
        sealStyle: sealStyle,
        details: details,
        cancelLabel: cancelLabel,
        confirmLabel: confirmLabel,
        deliveringHint: deliveringHint,
        deliveredHint: deliveredHint,
        failureHint: failureHint,
        dismissOnFailure: dismissOnFailure,
        deliveryDuration: deliveryDuration,
        autoConfirm: autoConfirm,
        reduceMotionOverride: reduceMotion ? true : null,
        onConfirm: onConfirm,
      );
    },
    transitionBuilder: (ctx, animation, _, child) {
      if (reduceMotion) return child;
      return _WaxDeliveryDialogTransition(animation: animation, child: child);
    },
  );
  return result == true;
}

class _WaxDeliveryDialogTransition extends StatefulWidget {
  const _WaxDeliveryDialogTransition({
    required this.animation,
    required this.child,
  });

  final Animation<double> animation;
  final Widget child;

  @override
  State<_WaxDeliveryDialogTransition> createState() =>
      _WaxDeliveryDialogTransitionState();
}

class _WaxDeliveryDialogTransitionState
    extends State<_WaxDeliveryDialogTransition> {
  static final Animatable<double> _scaleTween = Tween<double>(
    begin: 0.955,
    end: 1.0,
  );

  late CurvedAnimation _curved;
  late Animation<double> _scaleAnimation;

  @override
  void initState() {
    super.initState();
    _curved = CurvedAnimation(
      parent: widget.animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _scaleAnimation = _scaleTween.animate(_curved);
  }

  @override
  void didUpdateWidget(covariant _WaxDeliveryDialogTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _curved.dispose();
      _curved = CurvedAnimation(
        parent: widget.animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      _scaleAnimation = _scaleTween.animate(_curved);
    }
  }

  @override
  void dispose() {
    _curved.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _curved,
      child: ScaleTransition(scale: _scaleAnimation, child: widget.child),
    );
  }
}

/// 柔光光雾封蜡投递确认卡（`transfer-glow`）独立封装组件。
///
/// 完整适配 6 套 `GalleryThemePack`（`OpticalRimOverlay`、`glassFillElevated`、
/// `opticalCardShadows`、`0.6px` 细边）、`AppMotion.reduceMotionOf`、
/// `320×568 @1.5x` 极端窄屏与平板 `440dp` 居中限宽。
class WaxDeliveryGlowDialog extends StatefulWidget {
  const WaxDeliveryGlowDialog({
    super.key,
    required this.theme,
    this.title = '确认封蜡投递',
    this.subtitle = '加密封存后将送达伴侣的同框信箱',
    this.heroLabel = '时光胶囊启封日',
    required this.heroValue,
    this.heroSubValue,
    this.sealStyle = WaxSealStyle.amberHearts,
    required this.details,
    this.cancelLabel = '再检查一下',
    this.confirmLabel = '确认封蜡寄出',
    this.deliveringHint = '正在封蜡加密投递…',
    this.deliveredHint = '已安全封存送达',
    this.failureHint = '封蜡投递未完成，请检查后重试',
    this.dismissOnFailure = true,
    this.deliveryDuration = defaultDeliveryDuration,
    this.autoConfirm = false,
    this.reduceMotionOverride,
    this.onConfirm,
    this.onCancelled,
    this.onDelivered,
  });

  /// 默认柔光投递动效时长（严控 `<= 0.9s`，不卡用户等待）。
  static const Duration defaultDeliveryDuration = Duration(milliseconds: 800);

  /// 硬性时长红线上限（`900ms`）。
  static const Duration maxDeliveryDuration = Duration(milliseconds: 900);

  /// 最小可感知柔光动效时长。
  static const Duration minDeliveryDuration = Duration(milliseconds: 360);

  /// SAF / 长耗时异步动作返回后，绿色完成态最少可见停留时长（避免同帧闪退）。
  static const Duration minDeliveredVisibleDuration = Duration(
    milliseconds: 240,
  );

  /// 无障碍减少动态效果下的瞬切展示定格时长（由 `AnimationController` 驱动，零裸 `Timer`）。
  static const Duration reducedMotionSettleDuration = Duration(
    milliseconds: 60,
  );

  /// 手机端左右安全留白。
  static const double phoneHorizontalMargin = 20.0;

  /// 平板端居中最大宽度。
  static const double tabletMaxWidth = 440.0;

  /// 规范化柔光过渡时长，严格保证 `<= 900ms`。
  static Duration clampDeliveryDuration(Duration requested) {
    final int ms = requested.inMilliseconds.clamp(
      minDeliveryDuration.inMilliseconds,
      maxDeliveryDuration.inMilliseconds,
    );
    return Duration(milliseconds: ms);
  }

  final AdaptivePhotoTheme theme;
  final String title;
  final String subtitle;
  final String heroLabel;
  final String heroValue;
  final String? heroSubValue;
  final WaxSealStyle sealStyle;
  final List<WaxDeliveryDetailRow> details;
  final String cancelLabel;
  final String confirmLabel;
  final String deliveringHint;
  final String deliveredHint;
  final String failureHint;

  /// `onConfirm` 返回 `false` 或抛异常时，弹窗模式默认关闭并返回 `false` 交由宿主展示精确错误；
  /// 设为 `false` 或无路由可关闭时，在卡片内直接展示明确错误横幅（绝不静默回退）。
  final bool dismissOnFailure;
  final Duration deliveryDuration;

  /// 为 `true` 时浮现即自动启动柔光封蜡投递动效并收口，不阻断既有提交链。
  final bool autoConfirm;

  /// 可选显式指定减弱动态效果（默认读取当前上下文的 `AppMotion.reduceMotionOf(context)`）。
  final bool? reduceMotionOverride;

  /// 点击确认或自动投递时并行执行的异步封存/导出动作。
  /// 返回 `false` 或抛出异常时中止收口。
  final Future<bool> Function()? onConfirm;

  /// 独立嵌入式使用时拦截取消回调；未提供时自动 `Navigator.of(context).pop(false)`。
  final VoidCallback? onCancelled;

  /// 独立嵌入式使用时拦截送达完成回调；未提供时自动 `Navigator.of(context).pop(true)`。
  final VoidCallback? onDelivered;

  @override
  State<WaxDeliveryGlowDialog> createState() => _WaxDeliveryGlowDialogState();
}

class _WaxDeliveryGlowDialogState extends State<WaxDeliveryGlowDialog>
    with SingleTickerProviderStateMixin {
  static const double _deliveredStageThreshold = 0.58;

  late final AnimationController _glowCtrl;
  late final CurvedAnimation _statusPillFadeAnimation;
  late final List<_GlowMistSpeck> _specks;

  WaxDeliveryGlowPhase _phase = WaxDeliveryGlowPhase.review;
  bool _autoStarted = false;
  bool _actionPending = false;
  bool _actionFailed = false;
  bool _actionSucceeded = false;
  bool _completionDispatched = false;
  bool _playedSnapHaptic = false;
  String? _inlineErrorText;
  double? _deliveredEntryGlowValue;
  Timer? _minDeliveredHoldTimer;

  @override
  void initState() {
    super.initState();
    _glowCtrl =
        AnimationController(
            vsync: this,
            duration: WaxDeliveryGlowDialog.clampDeliveryDuration(
              widget.deliveryDuration,
            ),
          )
          ..addListener(_onGlowTick)
          ..addStatusListener(_onGlowStatus);
    _statusPillFadeAnimation = CurvedAnimation(
      parent: _glowCtrl,
      curve: const Interval(0.0, 0.18, curve: Curves.easeOutCubic),
    );

    final rng = math.Random(20270520);
    _specks = List<_GlowMistSpeck>.generate(12, (index) {
      final double lane = (index + 0.5) / 12.0;
      return _GlowMistSpeck(
        xFraction: (lane + (rng.nextDouble() - 0.5) * 0.08).clamp(0.06, 0.94),
        startYFraction: 0.62 + rng.nextDouble() * 0.32,
        riseDistance: 18.0 + rng.nextDouble() * 24.0,
        driftX: (rng.nextDouble() - 0.5) * 14.0,
        radius: 1.3 + rng.nextDouble() * 1.4,
        phaseOffset: rng.nextDouble() * 0.28,
        warmGoldBias: index.isEven ? 0.85 : 0.35,
      );
    }, growable: false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.autoConfirm && !_autoStarted) {
      _autoStarted = true;
      _beginDelivery(fromAutoConfirm: true);
    }
  }

  @override
  void didUpdateWidget(covariant WaxDeliveryGlowDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.deliveryDuration != widget.deliveryDuration &&
        _phase == WaxDeliveryGlowPhase.review) {
      _glowCtrl.duration = WaxDeliveryGlowDialog.clampDeliveryDuration(
        widget.deliveryDuration,
      );
    }
  }

  @override
  void dispose() {
    _minDeliveredHoldTimer?.cancel();
    _minDeliveredHoldTimer = null;
    _statusPillFadeAnimation.dispose();
    _glowCtrl.removeListener(_onGlowTick);
    _glowCtrl.removeStatusListener(_onGlowStatus);
    _glowCtrl.dispose();
    super.dispose();
  }

  bool get _isBusy => _phase != WaxDeliveryGlowPhase.review;

  bool _effectiveReduceMotion(BuildContext context) =>
      widget.reduceMotionOverride ?? AppMotion.reduceMotionOf(context);

  void _onGlowTick() {
    if (!mounted || _phase == WaxDeliveryGlowPhase.review) return;
    if (_phase == WaxDeliveryGlowPhase.delivering &&
        _glowCtrl.value >= _deliveredStageThreshold &&
        !_actionPending &&
        !_actionFailed) {
      _enterDeliveredPhase();
    }
  }

  void _onGlowStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _tryFinishDelivery();
    }
  }

  void _enterDeliveredPhase() {
    if (_phase == WaxDeliveryGlowPhase.delivered) return;
    _deliveredEntryGlowValue = _glowCtrl.value.clamp(0.0, 1.0);
    if (!_playedSnapHaptic) {
      _playedSnapHaptic = true;
      unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    }
    if (mounted) {
      setState(() => _phase = WaxDeliveryGlowPhase.delivered);
    }
  }

  void _beginDelivery({bool fromAutoConfirm = false}) {
    if (_isBusy || _completionDispatched) return;
    final bool reduceMotion = _effectiveReduceMotion(context);
    if (!fromAutoConfirm) {
      V3HapticsBridge.trigger('light_tap');
    }

    _minDeliveredHoldTimer?.cancel();
    _minDeliveredHoldTimer = null;
    _actionFailed = false;
    _inlineErrorText = null;
    _deliveredEntryGlowValue = null;
    _actionSucceeded = widget.onConfirm == null;
    _actionPending = widget.onConfirm != null;
    _playedSnapHaptic = false;

    if (reduceMotion) {
      // 无障碍减少动态效果：跳过粒子与漫雾过渡，简洁瞬切至完成提示并快速收口。
      _glowCtrl.duration = WaxDeliveryGlowDialog.reducedMotionSettleDuration;
      _phase = _actionPending
          ? WaxDeliveryGlowPhase.delivering
          : WaxDeliveryGlowPhase.delivered;
      if (_phase == WaxDeliveryGlowPhase.delivered) {
        _deliveredEntryGlowValue = 0.0;
      }
      if (!fromAutoConfirm && mounted) {
        setState(() {});
      }
      _glowCtrl.forward(from: 0.0);
    } else {
      _glowCtrl.duration = WaxDeliveryGlowDialog.clampDeliveryDuration(
        widget.deliveryDuration,
      );
      _phase = WaxDeliveryGlowPhase.delivering;
      if (!fromAutoConfirm && mounted) {
        setState(() {});
      }
      _glowCtrl.forward(from: 0.0);
    }

    final confirmAction = widget.onConfirm;
    if (confirmAction != null) {
      unawaited(_runConfirmAction(confirmAction, reduceMotion: reduceMotion));
    }
  }

  Future<void> _runConfirmAction(
    Future<bool> Function() action, {
    required bool reduceMotion,
  }) async {
    bool ok = false;
    try {
      ok = await action();
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    _actionPending = false;
    if (!ok) {
      _actionFailed = true;
      _glowCtrl.stop();
      final navigator = Navigator.maybeOf(context);
      final bool canPopToHost =
          widget.onCancelled != null ||
          (navigator != null &&
              navigator.canPop() &&
              ModalRoute.of(context)?.isCurrent == true);
      if (widget.autoConfirm || (widget.dismissOnFailure && canPopToHost)) {
        _dispatchCancelled();
      } else {
        _glowCtrl.reset();
        setState(() {
          _phase = WaxDeliveryGlowPhase.review;
          _inlineErrorText = widget.failureHint;
        });
      }
      return;
    }

    _actionSucceeded = true;
    if (reduceMotion || _glowCtrl.value >= _deliveredStageThreshold) {
      _enterDeliveredPhase();
    }
    if (_glowCtrl.status == AnimationStatus.completed) {
      _tryFinishDelivery();
    }
  }

  void _tryFinishDelivery() {
    if (!mounted ||
        _completionDispatched ||
        _actionPending ||
        _actionFailed ||
        !_actionSucceeded) {
      return;
    }
    _enterDeliveredPhase();

    final bool reduceMotion = _effectiveReduceMotion(context);
    if (!reduceMotion) {
      final int totalMs = (_glowCtrl.duration ??
              WaxDeliveryGlowDialog.defaultDeliveryDuration)
          .inMilliseconds;
      final double entryVal = (_deliveredEntryGlowValue ?? 1.0).clamp(0.0, 1.0);
      final int shownDuringAnimMs = ((1.0 - entryVal) * totalMs).round();
      final int minHoldMs =
          WaxDeliveryGlowDialog.minDeliveredVisibleDuration.inMilliseconds;
      final int remainingHoldMs = minHoldMs - shownDuringAnimMs;
      if (remainingHoldMs > 0) {
        _minDeliveredHoldTimer ??= Timer(
          Duration(milliseconds: remainingHoldMs),
          () {
            _minDeliveredHoldTimer = null;
            _dispatchDeliveredNow();
          },
        );
        return;
      }
    }

    _dispatchDeliveredNow();
  }

  void _dispatchDeliveredNow() {
    if (!mounted ||
        _completionDispatched ||
        _actionPending ||
        _actionFailed ||
        !_actionSucceeded) {
      return;
    }
    _completionDispatched = true;
    final onDelivered = widget.onDelivered;
    if (onDelivered != null) {
      onDelivered();
      return;
    }
    final navigator = Navigator.maybeOf(context);
    if (navigator != null &&
        navigator.canPop() &&
        ModalRoute.of(context)?.isCurrent == true) {
      navigator.pop(true);
    }
  }

  void _dispatchCancelled() {
    if (_completionDispatched) return;
    _completionDispatched = true;
    final onCancelled = widget.onCancelled;
    if (onCancelled != null) {
      onCancelled();
      return;
    }
    final navigator = Navigator.maybeOf(context);
    if (navigator != null &&
        navigator.canPop() &&
        ModalRoute.of(context)?.isCurrent == true) {
      navigator.pop(false);
    }
  }

  void _handleCancelTap() {
    if (_isBusy) return;
    V3HapticsBridge.trigger('light_tap');
    _dispatchCancelled();
  }

  @override
  Widget build(BuildContext context) {
    final AdaptivePhotoTheme theme = widget.theme;
    final AppWindowSpec spec = AppWindowSpec.of(context);
    final bool reduceMotion = _effectiveReduceMotion(context);
    final bool compact = !spec.isTabletDevice && spec.width <= 345.0;
    final double cardRadius = math.max(24.0, theme.cardRadius + 4.0);

    final Color detailSurface = theme.isLight
        ? Color.lerp(theme.canvasBase, theme.surfaceSecondary, 0.24)!
        : Color.lerp(theme.surfaceSecondary, theme.cardSurfaceBg, 0.36)!;

    final EdgeInsetsGeometry outerPadding = spec.isTabletDevice
        ? const EdgeInsets.symmetric(horizontal: 28, vertical: 20)
        : const EdgeInsets.symmetric(
            horizontal: WaxDeliveryGlowDialog.phoneHorizontalMargin,
            vertical: 16,
          );

    return PopScope(
      canPop: !_isBusy,
      child: SafeArea(
        child: Center(
          child: Padding(
            padding: outerPadding,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: WaxDeliveryGlowDialog.tabletMaxWidth,
                maxHeight: math.max(260.0, spec.height - 48.0),
              ),
              child: Material(
                type: MaterialType.transparency,
                child: Container(
                  key: const Key('wax_delivery_glow_dialog'),
                  decoration: BoxDecoration(
                    color: theme.glassFillElevated,
                    borderRadius: BorderRadius.circular(cardRadius),
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: 0.6,
                    ),
                    boxShadow: theme.opticalCardShadows(elevation: 1.45),
                  ),
                  child: OpticalRimOverlay(
                    theme: theme,
                    borderRadius: math.max(0.0, cardRadius - 0.6),
                    strokeWidth: 0.65,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(cardRadius),
                      child: SingleChildScrollView(
                        physics: const BouncingScrollPhysics(),
                        padding: compact
                            ? const EdgeInsets.fromLTRB(16, 16, 16, 16)
                            : const EdgeInsets.fromLTRB(22, 22, 22, 20),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            _buildHeader(theme, compact: compact),
                            SizedBox(height: compact ? 14 : 18),
                            _buildDetailStage(
                              theme: theme,
                              detailSurface: detailSurface,
                              compact: compact,
                              reduceMotion: reduceMotion,
                            ),
                            if (_inlineErrorText != null) ...<Widget>[
                              const SizedBox(height: 10),
                              Container(
                                key: const Key(
                                  'wax_delivery_glow_error_banner',
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: theme.dangerColor.withValues(
                                    alpha: theme.isLight ? 0.10 : 0.18,
                                  ),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: theme.dangerColor.withValues(
                                      alpha: 0.36,
                                    ),
                                    width: 0.6,
                                  ),
                                ),
                                child: Row(
                                  children: <Widget>[
                                    Icon(
                                      Icons.error_outline_rounded,
                                      size: 15,
                                      color: theme.dangerColor,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        _inlineErrorText!,
                                        style: ThemeTypography.metaStyle(
                                          color: theme.dangerColor,
                                          fontSize: compact ? 11.4 : 12.0,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            SizedBox(height: compact ? 14 : 18),
                            _buildActionRow(theme, compact: compact),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(AdaptivePhotoTheme theme, {required bool compact}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                widget.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.sectionHeadingStyle(
                  color: theme.textPrimary,
                  fontSize: compact ? 17.5 : 19.5,
                  fontWeight: FontWeight.w700,
                  height: 1.28,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                widget.subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.editorialCaptionStyle(
                  color: theme.textSecondary,
                  fontSize: compact ? 12.0 : 12.8,
                  height: 1.38,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 4),
        Semantics(
          button: true,
          enabled: !_isBusy,
          excludeSemantics: true,
          label: '关闭封蜡确认卡',
          child: Listener(
            behavior: HitTestBehavior.opaque,
            child: SpringPressable(
              key: const Key('wax_delivery_glow_close_btn'),
              onTap: _isBusy ? null : _handleCancelTap,
              borderRadius: 999,
              rippleColor: theme.accent,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: theme.surfaceSecondary.withValues(
                        alpha: _isBusy ? 0.55 : 0.92,
                      ),
                      border: Border.all(
                        color: theme.cardBorderColor,
                        width: 0.6,
                      ),
                    ),
                    child: Icon(
                      Icons.close_rounded,
                      size: 16,
                      color: theme.textSecondary.withValues(
                        alpha: _isBusy ? 0.45 : 0.92,
                      ),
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

  Widget _buildDetailStage({
    required AdaptivePhotoTheme theme,
    required Color detailSurface,
    required bool compact,
    required bool reduceMotion,
  }) {
    const double innerRadius = 20.0;
    final bool showGlowOverlay = _phase != WaxDeliveryGlowPhase.review;
    final double statusBottomReserve = showGlowOverlay
        ? (compact ? 46.0 : 52.0)
        : (compact ? 14.0 : 16.0);

    final Widget staticDetailsColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildHeroDateAndSeal(
          theme: theme,
          compact: compact,
          animateSealShimmer: showGlowOverlay && !reduceMotion,
        ),
        if (widget.details.isNotEmpty) ...<Widget>[
          SizedBox(height: compact ? 12 : 16),
          for (int i = 0; i < widget.details.length; i++) ...<Widget>[
            _buildDetailLine(
              theme: theme,
              row: widget.details[i],
              compact: compact,
            ),
            if (i < widget.details.length - 1)
              Padding(
                padding: EdgeInsets.symmetric(vertical: compact ? 8 : 10),
                child: Container(height: 0.6, color: theme.dividerColor),
              ),
          ],
        ],
      ],
    );

    return ClipRRect(
      key: const Key('wax_delivery_glow_detail_panel'),
      borderRadius: BorderRadius.circular(innerRadius),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: detailSurface,
          borderRadius: BorderRadius.circular(innerRadius),
          border: Border.all(color: theme.cardBorderColor, width: 0.6),
        ),
        child: Stack(
          children: <Widget>[
            AnimatedPadding(
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              padding: EdgeInsets.fromLTRB(
                compact ? 14 : 18,
                compact ? 14 : 18,
                compact ? 14 : 18,
                statusBottomReserve,
              ),
              child: staticDetailsColumn,
            ),
            if (showGlowOverlay)
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    key: const Key('wax_delivery_glow_mist_layer'),
                    painter: _ChampagneMistGlowPainter(
                      progressAnimation: _glowCtrl,
                      isDelivered: _phase == WaxDeliveryGlowPhase.delivered,
                      isLight: theme.isLight,
                      reduceMotion: reduceMotion,
                      sealAccent: widget.sealStyle.waxHighlight,
                      roseInk: theme.roseInk,
                      warmGoldInk: theme.warmGoldInk,
                      accentColor: theme.accent,
                      secondaryAccent: theme.secondaryAccent,
                      paperSurface: theme.paperFrameBg,
                      textPrimary: theme.textPrimary,
                      specks: _specks,
                    ),
                  ),
                ),
              ),
            if (showGlowOverlay)
              Positioned(
                left: 12,
                right: 12,
                bottom: compact ? 10 : 12,
                child: Center(
                  child: _buildStatusPill(
                    theme: theme,
                    compact: compact,
                    reduceMotion: reduceMotion,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeroDateAndSeal({
    required AdaptivePhotoTheme theme,
    required bool compact,
    required bool animateSealShimmer,
  }) {
    final double sealSize = compact ? 46 : 56;
    final Widget sealWidget = animateSealShimmer
        ? AnimatedBuilder(
            animation: _glowCtrl,
            builder: (context, _) {
              final double progress = _glowCtrl.value.clamp(0.0, 1.0);
              final double shimmerPhase = progress < 0.85
                  ? (progress / 0.85).clamp(0.0, 1.0)
                  : -1.0;
              return WaxSealMedallionWidget(
                key: const Key('wax_delivery_glow_seal'),
                style: widget.sealStyle,
                size: sealSize,
                shimmerPhase: shimmerPhase,
              );
            },
          )
        : WaxSealMedallionWidget(
            key: const Key('wax_delivery_glow_seal'),
            style: widget.sealStyle,
            size: sealSize,
            shimmerPhase: -1.0,
          );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                widget.heroLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: theme.textSecondary,
                  fontSize: compact ? 11.4 : 12.2,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  widget.heroValue,
                  key: const Key('wax_delivery_glow_hero_value'),
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.displayNumeralStyle(
                    color: theme.textPrimary,
                    fontSize: compact ? 24.0 : 28.0,
                    letterSpacing: -0.4,
                    height: 1.08,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (widget.heroSubValue != null &&
                  widget.heroSubValue!.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 3),
                Text(
                  widget.heroSubValue!.trim(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.monoMetaStyle(
                    color: theme.textSecondary,
                    fontSize: compact ? 10.6 : 11.2,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 10),
        sealWidget,
      ],
    );
  }

  Widget _buildDetailLine({
    required AdaptivePhotoTheme theme,
    required WaxDeliveryDetailRow row,
    required bool compact,
  }) {
    final TextStyle labelStyle = ThemeTypography.metaStyle(
      color: theme.textSecondary,
      fontSize: compact ? 11.8 : 12.6,
      fontWeight: FontWeight.w400,
      height: 1.38,
    );
    final TextStyle valueStyle = row.monoValue
        ? ThemeTypography.monoMetaStyle(
            color: theme.textPrimary,
            fontSize: compact ? 11.8 : 12.6,
            fontWeight: FontWeight.w500,
            height: 1.38,
          )
        : ThemeTypography.bodyStyle(
            color: theme.textPrimary,
            fontSize: compact ? 12.0 : 12.8,
            fontWeight: FontWeight.w500,
            height: 1.38,
          ).copyWith(fontFeatures: ThemeTypography.tabularFigures);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: compact ? 84 : 108),
          child: Text(
            row.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: labelStyle,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            row.value,
            textAlign: TextAlign.right,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: valueStyle,
          ),
        ),
      ],
    );
  }

  Widget _buildStatusPill({
    required AdaptivePhotoTheme theme,
    required bool compact,
    required bool reduceMotion,
  }) {
    final bool isDelivered = _phase == WaxDeliveryGlowPhase.delivered;
    final String hint = isDelivered
        ? widget.deliveredHint
        : widget.deliveringHint;
    final Color pillBg = Color.lerp(
      theme.paperFrameBg,
      theme.surfaceSecondary,
      theme.isLight ? 0.18 : 0.28,
    )!.withValues(alpha: theme.isLight ? 0.94 : 0.93);
    final Color pillBorder = isDelivered
        ? theme.successColor.withValues(alpha: theme.isLight ? 0.34 : 0.46)
        : theme.warmGoldInk.withValues(alpha: theme.isLight ? 0.32 : 0.36);
    final Color iconColor = isDelivered
        ? theme.successColor
        : theme.warmGoldInk;

    final Widget pillContent = clampResponsiveTextScale(
      context: context,
      maxScale: 1.2,
      child: Container(
        key: const Key('wax_delivery_glow_status_pill'),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 12 : 14,
          vertical: compact ? 6 : 7,
        ),
        decoration: BoxDecoration(
          color: pillBg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: pillBorder, width: 0.6),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: theme.pack.opticalShadowInk.withValues(
                alpha: theme.isLight ? 0.08 : 0.24,
              ),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              isDelivered
                  ? Icons.check_circle_rounded
                  : Icons.auto_awesome_rounded,
              size: compact ? 14 : 15,
              color: iconColor,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                hint,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: theme.textPrimary,
                  fontSize: compact ? 11.4 : 12.2,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (reduceMotion) {
      return pillContent;
    }
    return FadeTransition(
      opacity: _statusPillFadeAnimation,
      child: pillContent,
    );
  }

  Widget _buildActionRow(AdaptivePhotoTheme theme, {required bool compact}) {
    final String primaryLabel = switch (_phase) {
      WaxDeliveryGlowPhase.review => widget.confirmLabel,
      WaxDeliveryGlowPhase.delivering => '封蜡投递中…',
      WaxDeliveryGlowPhase.delivered => '已安全送达',
    };

    return clampResponsiveTextScale(
      context: context,
      maxScale: 1.25,
      child: Row(
        children: <Widget>[
          Expanded(
            child: Semantics(
              button: true,
              enabled: !_isBusy,
              excludeSemantics: true,
              label: widget.cancelLabel,
              child: SpringPressable(
                key: const Key('wax_delivery_glow_cancel_btn'),
                onTap: _isBusy ? null : _handleCancelTap,
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Container(
                  constraints: BoxConstraints(minHeight: compact ? 44 : 48),
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 10 : 14,
                    vertical: compact ? 10 : 12,
                  ),
                  decoration: BoxDecoration(
                    color: theme.surfaceSecondary.withValues(
                      alpha: _isBusy ? 0.56 : 1.0,
                    ),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: 0.6,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    widget.cancelLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary.withValues(
                        alpha: _isBusy ? 0.50 : 1.0,
                      ),
                      fontSize: compact ? 13.0 : 14.0,
                      fontWeight: FontWeight.w600,
                      height: 1.2,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Semantics(
              button: true,
              enabled: !_isBusy,
              excludeSemantics: true,
              label: primaryLabel,
              child: SpringPressable(
                key: const Key('wax_delivery_glow_confirm_btn'),
                onTap: _isBusy ? null : () => _beginDelivery(),
                borderRadius: 999,
                rippleColor: theme.controlActiveFg,
                child: Container(
                  constraints: BoxConstraints(minHeight: compact ? 44 : 48),
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 10 : 14,
                    vertical: compact ? 10 : 12,
                  ),
                  decoration: BoxDecoration(
                    color: _phase == WaxDeliveryGlowPhase.delivered
                        ? theme.successColor
                        : theme.controlActiveBg.withValues(
                            alpha: _isBusy ? 0.88 : 1.0,
                          ),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    primaryLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.bodyStyle(
                      color: _phase == WaxDeliveryGlowPhase.delivered
                          ? theme.onSuccess
                          : theme.controlActiveFg,
                      fontSize: compact ? 13.0 : 14.0,
                      fontWeight: FontWeight.w600,
                      height: 1.2,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GlowMistSpeck {
  const _GlowMistSpeck({
    required this.xFraction,
    required this.startYFraction,
    required this.riseDistance,
    required this.driftX,
    required this.radius,
    required this.phaseOffset,
    required this.warmGoldBias,
  });

  final double xFraction;
  final double startYFraction;
  final double riseDistance;
  final double driftX;
  final double radius;
  final double phaseOffset;
  final double warmGoldBias;
}

/// 纯 `CustomPainter` 香槟粉金柔雾微光与轻微漂浮光点绘制器：
/// 严禁使用任何 `BackdropFilter`、`ImageFilter.blur` 或 `MaskFilter.blur` 实时高斯模糊，
/// 仅用多层柔和渐变与软边径向微光点实现 120Hz 丝绸级柔光光雾质感。
class _ChampagneMistGlowPainter extends CustomPainter {
  const _ChampagneMistGlowPainter({
    required this.progressAnimation,
    required this.isDelivered,
    required this.isLight,
    required this.reduceMotion,
    required this.sealAccent,
    required this.roseInk,
    required this.warmGoldInk,
    required this.accentColor,
    required this.secondaryAccent,
    required this.paperSurface,
    required this.textPrimary,
    required this.specks,
  }) : super(repaint: progressAnimation);

  final Animation<double> progressAnimation;
  final bool isDelivered;
  final bool isLight;
  final bool reduceMotion;
  final Color sealAccent;
  final Color roseInk;
  final Color warmGoldInk;
  final Color accentColor;
  final Color secondaryAccent;
  final Color paperSurface;
  final Color textPrimary;
  final List<_GlowMistSpeck> specks;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    final Rect bounds = Offset.zero & size;
    final Color champagneRose = Color.lerp(
      isLight
          ? Color.lerp(roseInk, paperSurface, 0.52)!
          : Color.lerp(roseInk, accentColor, 0.25)!,
      sealAccent,
      0.20,
    )!;
    final Color champagneGold = Color.lerp(
      isLight
          ? Color.lerp(warmGoldInk, paperSurface, 0.56)!
          : Color.lerp(warmGoldInk, secondaryAccent, 0.22)!,
      sealAccent,
      0.18,
    )!;
    final Color warmIvoryGlow = isLight
        ? Color.lerp(paperSurface, warmGoldInk, 0.12)!
        : Color.lerp(textPrimary, warmGoldInk, 0.30)!;

    if (reduceMotion) {
      // 无障碍减少动态效果：极轻静态香槟金底缘柔雾，零位移粒子。
      final double staticAlpha = isLight ? 0.34 : 0.22;
      final Paint staticMist = Paint()
        ..shader = LinearGradient(
          begin: Alignment.bottomCenter,
          end: const Alignment(0.0, 0.05),
          colors: <Color>[
            champagneRose.withValues(alpha: staticAlpha),
            champagneGold.withValues(alpha: staticAlpha * 0.48),
            champagneGold.withValues(alpha: 0.0),
          ],
          stops: const <double>[0.0, 0.52, 1.0],
        ).createShader(bounds);
      canvas.drawRect(bounds, staticMist);
      return;
    }

    final double t = progressAnimation.value.clamp(0.0, 1.0);
    // 0..0.22 柔和涌起，0.22..0.85 饱满呼吸，0.85..1.0 温润收光
    final double riseIn = Curves.easeOutCubic.transform(
      (t / 0.22).clamp(0.0, 1.0),
    );
    final double settleTail = isDelivered
        ? (1.0 - 0.16 * Curves.easeInOut.transform(((t - 0.60) / 0.40).clamp(0.0, 1.0)))
        : 1.0;
    final double envelope = (riseIn * settleTail).clamp(0.0, 1.0);
    if (envelope <= 0.005) return;

    final double baseOpacity = (isLight ? 0.56 : 0.34) * envelope;

    // 1. 底部上涌香槟粉金柔雾底层（线性渐变平滑消隐，0 模糊）
    final Paint bottomVeilPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.bottomCenter,
        end: Alignment(0.0, ui.lerpDouble(0.32, -0.08, riseIn)!),
        colors: <Color>[
          champagneRose.withValues(alpha: baseOpacity),
          champagneGold.withValues(alpha: baseOpacity * 0.54),
          champagneGold.withValues(alpha: 0.0),
        ],
        stops: const <double>[0.0, 0.48, 1.0],
      ).createShader(bounds);
    canvas.drawRect(bounds, bottomVeilPaint);

    // 2. 双柔光径向云团（柔和偏移呼吸，模拟丝绸漫射柔光）
    final double driftWave = math.sin(t * math.pi);
    final Offset leftBloomCenter = Offset(
      size.width * (0.28 + driftWave * 0.08),
      size.height * (0.94 - riseIn * 0.10),
    );
    final double leftRadius = size.width * 0.64;
    final Paint leftBloomPaint = Paint()
      ..shader = RadialGradient(
        colors: <Color>[
          champagneRose.withValues(alpha: baseOpacity * 0.72),
          champagneGold.withValues(alpha: baseOpacity * 0.26),
          champagneGold.withValues(alpha: 0.0),
        ],
        stops: const <double>[0.0, 0.48, 1.0],
      ).createShader(
        Rect.fromCircle(center: leftBloomCenter, radius: leftRadius),
      );
    canvas.drawRect(bounds, leftBloomPaint);

    final Offset rightBloomCenter = Offset(
      size.width * (0.74 - driftWave * 0.08),
      size.height * (0.92 - riseIn * 0.12),
    );
    final double rightRadius = size.width * 0.58;
    final Paint rightBloomPaint = Paint()
      ..shader = RadialGradient(
        colors: <Color>[
          champagneGold.withValues(alpha: baseOpacity * 0.76),
          warmIvoryGlow.withValues(alpha: baseOpacity * 0.24),
          warmIvoryGlow.withValues(alpha: 0.0),
        ],
        stops: const <double>[0.0, 0.46, 1.0],
      ).createShader(
        Rect.fromCircle(center: rightBloomCenter, radius: rightRadius),
      );
    canvas.drawRect(bounds, rightBloomPaint);

    // 3. 12 枚轻微上浮的香槟金星尘光点（软径向渐变圆，0 MaskFilter.blur）
    for (final speck in specks) {
      final double localT = ((t - speck.phaseOffset) / (1.0 - speck.phaseOffset))
          .clamp(0.0, 1.0);
      if (localT <= 0.01 || localT >= 0.99) continue;
      final double speckEnvelope = math.sin(localT * math.pi);
      final double alpha =
          (isLight ? 0.68 : 0.56) * speckEnvelope * envelope;
      if (alpha <= 0.02) continue;

      final double cx =
          size.width * speck.xFraction + speck.driftX * localT;
      final double cy =
          size.height * speck.startYFraction - speck.riseDistance * localT;
      final Color speckColor = Color.lerp(
        champagneRose,
        warmIvoryGlow,
        speck.warmGoldBias,
      )!;
      final double haloRadius = speck.radius * 2.4;
      final Paint speckPaint = Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            speckColor.withValues(alpha: alpha),
            champagneGold.withValues(alpha: alpha * 0.35),
            champagneGold.withValues(alpha: 0.0),
          ],
          stops: const <double>[0.0, 0.45, 1.0],
        ).createShader(
          Rect.fromCircle(center: Offset(cx, cy), radius: haloRadius),
        );
      canvas.drawCircle(Offset(cx, cy), haloRadius, speckPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _ChampagneMistGlowPainter oldDelegate) {
    return oldDelegate.progressAnimation != progressAnimation ||
        oldDelegate.isDelivered != isDelivered ||
        oldDelegate.isLight != isLight ||
        oldDelegate.reduceMotion != reduceMotion ||
        oldDelegate.sealAccent != sealAccent ||
        oldDelegate.roseInk != roseInk ||
        oldDelegate.warmGoldInk != warmGoldInk ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.secondaryAccent != secondaryAccent ||
        oldDelegate.paperSurface != paperSurface ||
        oldDelegate.textPrimary != textPrimary;
  }
}
