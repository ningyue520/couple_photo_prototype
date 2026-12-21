import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/background_import_coordinator.dart';
import '../services/haptics_service.dart';
import '../services/guest_showcase_lock_controller.dart';
import '../services/import_report_history_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'glass_toast.dart';
import 'optical_surface_card.dart';
import 'top_dynamic_status_slot.dart';

/// V10.0 极净顶部后台导入呼吸进度胶囊：
/// - 挂载于首页壳层或相册页顶部安全区下方，后台静默导入时柔和浮现；
/// - 严守阳光桌面纯色 + `0.6px` 发丝描边 + `WithYouMono` 精密计数，内置呼吸指示点与细进度条；
/// - 运行中支持一键取消，完成或取消后丝滑自动退场，空闲态零占位零渲染开销。
class FloatingImportProgressPill extends StatefulWidget {
  const FloatingImportProgressPill({
    super.key,
    required this.theme,
    this.coordinator,
    this.topPadding,
    this.onTap,
    this.coordinateWithTopSlot = true,
  });

  final AdaptivePhotoTheme theme;
  final BackgroundImportCoordinator? coordinator;
  final double? topPadding;
  final VoidCallback? onTap;
  final bool coordinateWithTopSlot;

  @override
  State<FloatingImportProgressPill> createState() =>
      _FloatingImportProgressPillState();
}

class _FloatingImportProgressPillState extends State<FloatingImportProgressPill>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  bool _reduceMotion = false;

  BackgroundImportCoordinator get _coordinator =>
      widget.coordinator ?? BackgroundImportCoordinator.instance;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
    _coordinator.stateListenable.addListener(_onCoordinatorChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = AppMotion.reduceMotionOf(context);
    _syncPulseAnimation(_coordinator.state);
  }

  @override
  void didUpdateWidget(covariant FloatingImportProgressPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coordinator != widget.coordinator) {
      (oldWidget.coordinator ?? BackgroundImportCoordinator.instance)
          .stateListenable
          .removeListener(_onCoordinatorChanged);
      _coordinator.stateListenable.addListener(_onCoordinatorChanged);
      _syncPulseAnimation(_coordinator.state);
    }
  }

  @override
  void dispose() {
    _coordinator.stateListenable.removeListener(_onCoordinatorChanged);
    _pulseCtrl.dispose();
    super.dispose();
  }

  void _onCoordinatorChanged() {
    if (!mounted) return;
    _syncPulseAnimation(_coordinator.state);
  }

  void _syncPulseAnimation(BackgroundImportState state) {
    if (state.isActive && !_reduceMotion) {
      if (!_pulseCtrl.isAnimating) {
        unawaited(_pulseCtrl.repeat(reverse: true));
      }
    } else if (_pulseCtrl.isAnimating) {
      _pulseCtrl.stop();
      _pulseCtrl.value = 1.0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final lock = GuestShowcaseLockController.instance;
    return AnimatedBuilder(
      animation: lock,
      builder: (context, _) =>
          lock.locked ? const SizedBox.shrink() : _unlocked(context),
    );
  }

  Widget _unlocked(BuildContext context) {
    final bool reduceMotion = _reduceMotion;
    final double topInset = MediaQuery.paddingOf(context).top;
    // 默认下移至顶栏下方（topInset + 60dp），避免压盖或被相册/首页悬浮顶栏压死。
    final double baseTop = widget.topPadding ?? (topInset + 60.0);

    return ValueListenableBuilder<bool>(
      valueListenable: GlassToast.isVisibleNotifier,
      builder: (context, toastVisible, _) {
        final double resolvedTop = (toastVisible && baseTop < topInset + 62.0)
            ? (topInset + 62.0)
            : baseTop;
        return ValueListenableBuilder<BackgroundImportState>(
          valueListenable: _coordinator.stateListenable,
          builder: (context, state, _) {
            if (!state.isVisible &&
                !toastVisible &&
                widget.onTap != null &&
                widget.coordinator == null) {
              final history = ImportReportHistoryStore.instance;
              return AnimatedBuilder(
                animation: history,
                builder: (context, _) {
                  if (history.loadFailed ||
                      !history.reports.any(
                        (r) =>
                            r.failed > 0 ||
                            r.needsVerification > 0 ||
                            r.ackPending,
                      )) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: EdgeInsets.only(top: resolvedTop),
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ActionChip(
                        label: const Text('查看导入记录'),
                        onPressed: () {
                          if (!GuestShowcaseLockController.instance.locked) {
                            widget.onTap?.call();
                          }
                        },
                      ),
                    ),
                  );
                },
              );
            }
            final bool visibleInSlot = widget.coordinateWithTopSlot
                ? TopDynamicStatusCoordinator.canShowImportProgress(
                    toastVisible: toastVisible,
                    importVisible: state.isVisible,
                  )
                : state.isVisible;
            return IgnorePointer(
              ignoring: !visibleInSlot,
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, resolvedTop, 16, 0),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: AnimatedSwitcher(
                    duration: reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 220),
                    switchInCurve: AppMotion.switchCurve,
                    switchOutCurve: Curves.easeInCubic,
                    child: visibleInSlot
                        ? _buildPill(context, state, reduceMotion)
                        : const SizedBox.shrink(
                            key: ValueKey<String>(
                              'floating_import_pill_hidden',
                            ),
                          ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildPill(
    BuildContext context,
    BackgroundImportState state,
    bool reduceMotion,
  ) {
    final theme = widget.theme;
    final bool isActive = state.isActive;
    final bool isError = state.status == BackgroundImportStatus.failed;
    final bool isDone =
        state.status == BackgroundImportStatus.completed ||
        state.status == BackgroundImportStatus.partial;

    final Color indicatorColor = isError
        ? theme.dangerColor
        : (isDone ? theme.accent : theme.accent);

    return RepaintBoundary(
      key: const Key('floating_import_progress_pill'),
      child: Semantics(
        liveRegion: true,
        label: state.displayLabel,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: OpticalSurfaceCard(
              theme: theme,
              borderRadius: 999,
              compact: true,
              elevation: 1.0,
              color: theme.cardSurfaceBg,
              clipBehavior: Clip.antiAlias,
              child: Stack(
                alignment: Alignment.center,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 2, 6, 3),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _buildLeadingIndicator(
                          state: state,
                          color: indicatorColor,
                          reduceMotion: reduceMotion,
                        ),
                        const SizedBox(width: 9),
                        Flexible(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 7),
                            child: Text(
                              state.displayLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.monoMetaStyle(
                                color: theme.textPrimary,
                                fontSize: 12.0,
                                fontWeight: FontWeight.w500,
                                letterSpacing: 0.15,
                              ),
                            ),
                          ),
                        ),
                        if (isActive &&
                            state.status !=
                                BackgroundImportStatus.cancelling) ...<Widget>[
                          const SizedBox(width: 4),
                          Semantics(
                            button: true,
                            excludeSemantics: true,
                            label: '取消后台导入',
                            child: GestureDetector(
                              key: const Key('floating_import_cancel_btn'),
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                unawaited(
                                  HapticsService.instance.trigger(
                                    HapticCue.lightTap,
                                  ),
                                );
                                _coordinator.cancelCurrent();
                              },
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minWidth: 44,
                                  minHeight: 44,
                                ),
                                child: Center(
                                  widthFactor: 1.0,
                                  heightFactor: 1.0,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 5,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(999),
                                      color: theme.surfaceSecondary,
                                      border: Border.all(
                                        color: theme.cardBorderColor,
                                        width: 0.6,
                                      ),
                                    ),
                                    child: Text(
                                      '取消',
                                      style: ThemeTypography.metaStyle(
                                        color: theme.textSecondary,
                                        fontSize: 11.0,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ] else if (!isActive) ...<Widget>[
                          const SizedBox(width: 2),
                          Semantics(
                            button: true,
                            excludeSemantics: true,
                            label: '关闭导入提示',
                            child: GestureDetector(
                              key: const Key('floating_import_dismiss_btn'),
                              behavior: HitTestBehavior.opaque,
                              onTap: _coordinator.dismissBanner,
                              child: SizedBox(
                                width: 44,
                                height: 44,
                                child: Center(
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 16,
                                    color: theme.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  // 底部 2px 极净进度细线（水平内缩 18dp 避开胶囊圆角裁切，且纯 GPU scaleX 零重排）
                  Positioned(
                    left: 18,
                    right: 18,
                    bottom: 0,
                    height: 2.0,
                    child: IgnorePointer(
                      child: RepaintBoundary(
                        child: Stack(
                          fit: StackFit.expand,
                          children: <Widget>[
                            ColoredBox(
                              color: theme.dividerColor.withValues(alpha: 0.45),
                            ),
                            TweenAnimationBuilder<double>(
                              tween: Tween<double>(
                                end: (isDone
                                        ? 1.0
                                        : (isActive ? state.progress : 0.0))
                                    .clamp(0.0, 1.0),
                              ),
                              duration: reduceMotion
                                  ? Duration.zero
                                  : const Duration(milliseconds: 180),
                              curve: Curves.easeOutCubic,
                              builder: (context, frac, child) => Transform.scale(
                                alignment: Alignment.centerLeft,
                                scaleX: frac,
                                scaleY: 1.0,
                                child: child,
                              ),
                              child: ColoredBox(color: indicatorColor),
                            ),
                          ],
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
    );
  }

  Widget _buildLeadingIndicator({
    required BackgroundImportState state,
    required Color color,
    required bool reduceMotion,
  }) {
    if (!state.isActive) {
      final IconData icon = switch (state.status) {
        BackgroundImportStatus.completed ||
        BackgroundImportStatus.partial => Icons.check_circle_outline_rounded,
        BackgroundImportStatus.cancelled => Icons.pause_circle_outline_rounded,
        _ => Icons.error_outline_rounded,
      };
      return Icon(icon, size: 15, color: color);
    }

    if (reduceMotion) {
      return Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(shape: BoxShape.circle, color: color),
      );
    }

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _pulseCtrl,
        builder: (context, _) {
          final double t = _pulseCtrl.value;
          final double scale = 0.84 + t * 0.30;
          final double opacity = 0.55 + t * 0.45;
          return Transform.scale(
            scale: scale,
            child: Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color.withValues(alpha: opacity),
              ),
            ),
          );
        },
      ),
    );
  }
}
