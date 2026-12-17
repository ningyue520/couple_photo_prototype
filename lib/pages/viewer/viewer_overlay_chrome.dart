import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../utils/ambient_repeat_guard.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/spring_pressable.dart';

/// 全屏看图顶部悬浮透明栏（极净返回 / 翻回正面、页码、暗房参数与更多操作）。
class ViewerTopOverlayBar extends StatelessWidget {
  const ViewerTopOverlayBar({
    super.key,
    required this.visible,
    required this.isFlipped,
    required this.indexText,
    required this.theme,
    required this.onBackTap,
    required this.onMoreTap,
    this.onDarkroomInfoTap,
    this.liveMode,
    this.extraTrailingActions = const <Widget>[],
    this.moreButtonKey,
    this.isMoreMenuOpen = false,
  });

  final bool visible;
  final bool isFlipped;
  final String indexText;
  final Widget? liveMode;
  final AdaptivePhotoTheme theme;
  final VoidCallback onBackTap;
  final VoidCallback onMoreTap;
  final VoidCallback? onDarkroomInfoTap;
  final List<Widget> extraTrailingActions;

  /// 右上角「更多操作」圆钮锚点 Key（供液态吸附轻菜单精准对齐原地拉展）。
  final GlobalKey? moreButtonKey;

  /// 液态轻菜单是否处于展开态（控制圆钮图标平滑过渡为 `×`）。
  final bool isMoreMenuOpen;

  @override
  Widget build(BuildContext context) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        key: const Key('viewer_top_overlay_bar'),
        opacity: visible ? 1.0 : 0.0,
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 180),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 5, 10, 5),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: isFlipped ? '翻回正面' : '返回相册',
                    onTap: onBackTap,
                    child: Tooltip(
                      message: '返回',
                      child: SpringPressable(
                        onTap: onBackTap,
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 44,
                          ),
                          child: Center(
                            child: LiquidGlassContainer(
                              borderRadius: 999,
                              blurSigma: 0,
                              enableBlur: false,
                              fillColor: theme.glassFillElevated,
                              theme: theme,
                              child: SizedBox(
                                width: 36,
                                height: 36,
                                child: Center(
                                  child: Icon(
                                    Icons.arrow_back_ios_new_rounded,
                                    size: 17,
                                    color: theme.textPrimary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (!isFlipped) ...<Widget>[
                    const SizedBox(width: 6),
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: <Widget>[
                              LiquidGlassContainer(
                                borderRadius: 999,
                                blurSigma: 0,
                                enableBlur: false,
                                fillColor: theme.glassFillElevated,
                                theme: theme,
                                child: Container(
                                  height: 36,
                                  alignment: Alignment.center,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      ?liveMode,
                                      Text(
                                        indexText,
                                        style: ThemeTypography.monoMetaStyle(
                                          color: theme.textPrimary,
                                          fontSize: 11.5,
                                          letterSpacing: 1.2,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (onDarkroomInfoTap != null) ...<Widget>[
                                const SizedBox(width: 4),
                                Semantics(
                                  button: true,
                                  excludeSemantics: true,
                                  label: '查看照片暗房参数与色票',
                                  onTap: onDarkroomInfoTap,
                                  child: Tooltip(
                                    message: '暗房参数',
                                    child: SpringPressable(
                                      key: const Key('viewer_darkroom_info_btn'),
                                      onTap: onDarkroomInfoTap,
                                      borderRadius: 999,
                                      rippleColor: theme.accent,
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          minWidth: 44,
                                          minHeight: 44,
                                        ),
                                        child: Center(
                                          child: LiquidGlassContainer(
                                            borderRadius: 999,
                                            blurSigma: 0,
                                            enableBlur: false,
                                            fillColor: theme.glassFillElevated,
                                            theme: theme,
                                            child: SizedBox(
                                              width: 36,
                                              height: 36,
                                              child: Center(
                                                child: Icon(
                                                  Icons.info_outline_rounded,
                                                  size: 17.5,
                                                  color: theme.textPrimary,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                              for (final action in extraTrailingActions) ...<Widget>[
                                const SizedBox(width: 4),
                                action,
                              ],
                              const SizedBox(width: 4),
                              Semantics(
                                button: true,
                                excludeSemantics: true,
                                label: isMoreMenuOpen ? '关闭更多操作' : '更多操作',
                                onTap: onMoreTap,
                                child: Tooltip(
                                  message: isMoreMenuOpen ? '关闭更多操作' : '更多操作',
                                  child: SpringPressable(
                                    onTap: onMoreTap,
                                    borderRadius: 999,
                                    rippleColor: theme.accent,
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        minWidth: 44,
                                        minHeight: 44,
                                      ),
                                      child: Center(
                                        child: LiquidGlassContainer(
                                          key: moreButtonKey,
                                          borderRadius: 999,
                                          blurSigma: 0,
                                          enableBlur: false,
                                          fillColor: isMoreMenuOpen
                                              ? (theme.isLight
                                                    ? theme.paperFrameBg
                                                    : theme.glassFillElevated)
                                              : theme.glassFillElevated,
                                          theme: theme,
                                          child: SizedBox(
                                            width: 36,
                                            height: 36,
                                            child: Center(
                                              child: AnimatedSwitcher(
                                                duration: reduceMotion
                                                    ? Duration.zero
                                                    : const Duration(
                                                        milliseconds: 220,
                                                      ),
                                                switchInCurve:
                                                    Curves.easeOutCubic,
                                                switchOutCurve:
                                                    Curves.easeInCubic,
                                                transitionBuilder:
                                                    (child, animation) {
                                                      if (reduceMotion) {
                                                        return child;
                                                      }
                                                      final bool isCloseChild =
                                                          child.key ==
                                                          const ValueKey<
                                                            String
                                                          >(
                                                            'viewer_more_icon_close',
                                                          );
                                                      return FadeTransition(
                                                        opacity: animation,
                                                        child:
                                                            RotationTransition(
                                                              turns:
                                                                  Tween<double>(
                                                                    begin:
                                                                        isCloseChild
                                                                        ? -0.25
                                                                        : 0.25,
                                                                    end: 0.0,
                                                                  ).animate(
                                                                    animation,
                                                                  ),
                                                              child:
                                                                  ScaleTransition(
                                                                    scale:
                                                                        Tween<
                                                                          double
                                                                        >(
                                                                          begin:
                                                                              0.72,
                                                                          end:
                                                                              1.0,
                                                                        ).animate(
                                                                          animation,
                                                                        ),
                                                                    child:
                                                                        child,
                                                                  ),
                                                            ),
                                                      );
                                                    },
                                                child: isMoreMenuOpen
                                                    ? Icon(
                                                        Icons.close_rounded,
                                                        key:
                                                            const ValueKey<
                                                              String
                                                            >(
                                                              'viewer_more_icon_close',
                                                            ),
                                                        size: 18.0,
                                                        color:
                                                            theme.textPrimary,
                                                      )
                                                    : Icon(
                                                        Icons
                                                            .more_horiz_rounded,
                                                        key:
                                                            const ValueKey<
                                                              String
                                                            >(
                                                              'viewer_more_icon_more',
                                                            ),
                                                        size: 18.5,
                                                        color:
                                                            theme.textPrimary,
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
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 全屏看图底部悬浮信息岛（单卡一体玻璃岛：短句地点、唯一红心收藏与内嵌底缘上滑翻面引导）。
class ViewerBottomOverlayBar extends StatelessWidget {
  const ViewerBottomOverlayBar({
    super.key,
    required this.visible,
    required this.photo,
    required this.whisperCount,
    required this.theme,
    required this.onFlipToBackTap,
    this.extraHeartListenable,
    this.heartButtonKey,
    this.onHeartTap,
    this.trailingFavoriteSlot,
    this.flipHintAnimation,
    this.hasVoiceNote = false,
    this.isVoicePlaying = false,
    this.onVoiceTap,
    this.onInfoCardTap,
    this.showFlipHint = true,
    this.compactLandscape = false,
  });

  final bool visible;
  final PhotoItem photo;
  final int whisperCount;
  final ValueListenable<int>? extraHeartListenable;
  final GlobalKey? heartButtonKey;
  final AdaptivePhotoTheme theme;
  final VoidCallback? onHeartTap;

  /// V11.5 右侧唯一「❤️ 收藏红心」开关槽位（取代原无限叠加 `✨ N` 计数钮）。
  final Widget? trailingFavoriteSlot;
  final VoidCallback onFlipToBackTap;
  final ValueListenable<double>? flipHintAnimation;
  final bool hasVoiceNote;
  final bool isVoicePlaying;
  final VoidCallback? onVoiceTap;
  final VoidCallback? onInfoCardTap;
  final bool showFlipHint;

  /// 手机矮横屏紧凑单行模式（隐藏副标题与上滑翻面底缘，保持 >70% 照片净空）。
  final bool compactLandscape;

  static void _absorbOverlayTap() {}

  @override
  Widget build(BuildContext context) {
    final String primaryLine = <String>[
      if (photo.timeLabel.trim().isNotEmpty) photo.timeLabel.trim(),
      if (photo.caption.trim().isNotEmpty) photo.caption.trim(),
    ].join(' · ');
    final String secondaryLine = <String>[
      if (photo.location.trim().isNotEmpty) photo.location.trim(),
      if (photo.weatherTag.trim().isNotEmpty) photo.weatherTag.trim(),
    ].join(' · ');
    final bool renderFlipEdge = showFlipHint && !compactLandscape;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);

    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        key: const Key('viewer_bottom_overlay_bar'),
        opacity: visible ? 1.0 : 0.0,
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 180),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: compactLandscape
                ? const EdgeInsets.fromLTRB(14, 2, 14, 4)
                : const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _absorbOverlayTap,
              child: LiquidGlassContainer(
                theme: theme,
                borderRadius: compactLandscape ? 16 : 20,
                blurSigma: 0,
                enableBlur: false,
                fillColor: theme.glassFillElevated,
                padding: EdgeInsets.zero,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Padding(
                      padding: compactLandscape
                          ? const EdgeInsets.fromLTRB(12, 3, 8, 3)
                          : EdgeInsets.fromLTRB(
                              14,
                              8,
                              10,
                              renderFlipEdge ? 6 : 8,
                            ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: <Widget>[
                          Expanded(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: onInfoCardTap,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  if (primaryLine.isNotEmpty)
                                    Text(
                                      primaryLine,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.bodyStyle(
                                        fontSize: compactLandscape ? 13 : 13.8,
                                        height: 1.22,
                                        color: theme.textPrimary,
                                      ).copyWith(
                                        fontFeatures:
                                            ThemeTypography.tabularFigures,
                                      ),
                                    ),
                                  if (!compactLandscape &&
                                      primaryLine.isNotEmpty &&
                                      secondaryLine.isNotEmpty)
                                    const SizedBox(height: 2),
                                  if (!compactLandscape &&
                                      secondaryLine.isNotEmpty)
                                    Text(
                                      secondaryLine,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.metaStyle(
                                        fontSize: 11.2,
                                        height: 1.2,
                                        color: theme.textSecondary,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          if (hasVoiceNote && onVoiceTap != null) ...<Widget>[
                            Semantics(
                              button: true,
                              excludeSemantics: true,
                              label: isVoicePlaying ? '暂停照片留声' : '播放照片留声',
                              onTap: onVoiceTap,
                              child: GestureDetector(
                                key: const Key('viewer_overlay_voice_btn'),
                                behavior: HitTestBehavior.opaque,
                                onTap: () {
                                  V3HapticsBridge.trigger('light_tap');
                                  onVoiceTap?.call();
                                },
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minWidth: compactLandscape ? 36 : 40,
                                    minHeight: compactLandscape ? 36 : 40,
                                  ),
                                  child: Center(
                                    child: Container(
                                      width: 32,
                                      height: 32,
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: isVoicePlaying
                                            ? theme.accent
                                            : theme.surfaceSecondary.withValues(
                                                alpha: theme.isLight
                                                    ? 0.72
                                                    : 0.78,
                                              ),
                                        border: Border.all(
                                          color: isVoicePlaying
                                              ? theme.accent
                                              : theme.cardBorderColor,
                                          width: 0.6,
                                        ),
                                      ),
                                      child: isVoicePlaying
                                          ? RepaintBoundary(
                                              child: MiniVoiceBarsIndicator(
                                                color: theme.onAccent,
                                                size: const Size(14, 12),
                                              ),
                                            )
                                          : Icon(
                                              Icons.graphic_eq_rounded,
                                              size: 15,
                                              color: theme.accent,
                                            ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                          ],
                          ?trailingFavoriteSlot,
                        ],
                      ),
                    ),
                    if (renderFlipEdge) ...<Widget>[
                      Container(
                        height: 0.6,
                        color: theme.cardBorderColor.withValues(alpha: 0.55),
                      ),
                      Semantics(
                        button: true,
                        excludeSemantics: true,
                        label: '上滑翻面查看悄悄话',
                        onTap: onFlipToBackTap,
                        child: GestureDetector(
                          key: const Key('viewer_flip_edge_handle'),
                          behavior: HitTestBehavior.opaque,
                          onTap: onFlipToBackTap,
                          child: AnimatedBuilder(
                            animation:
                                flipHintAnimation ??
                                const AlwaysStoppedAnimation<double>(0.0),
                            builder: (context, _) {
                              final double hint =
                                  (flipHintAnimation?.value ?? 0.0).clamp(
                                    0.0,
                                    1.0,
                                  );
                              if (whisperCount <= 0) {
                                return Transform.translate(
                                  offset: Offset(0, -2.5 * hint),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 7,
                                    ),
                                    child: Center(
                                      child: Container(
                                        width: 30 + 6 * hint,
                                        height: 2.6 + 0.4 * hint,
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            99,
                                          ),
                                          color: theme.accent.withValues(
                                            alpha: (0.68 + 0.28 * hint).clamp(
                                              0.0,
                                              1.0,
                                            ),
                                          ),
                                          boxShadow: hint > 0.02
                                              ? <BoxShadow>[
                                                  BoxShadow(
                                                    color: theme.accent
                                                        .withValues(
                                                          alpha: 0.42 * hint,
                                                        ),
                                                    blurRadius: 8 * hint,
                                                  ),
                                                ]
                                              : null,
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              }
                              return Transform.translate(
                                offset: Offset(0, -2.5 * hint),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 5,
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    mainAxisSize: MainAxisSize.max,
                                    children: <Widget>[
                                      Container(
                                        width: 18 + 4 * hint,
                                        height: 2.0 + 0.5 * hint,
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            99,
                                          ),
                                          color: theme.accent.withValues(
                                            alpha: (0.72 + 0.28 * hint).clamp(
                                              0.0,
                                              1.0,
                                            ),
                                          ),
                                          boxShadow: hint > 0.02
                                              ? <BoxShadow>[
                                                  BoxShadow(
                                                    color: theme.accent
                                                        .withValues(
                                                          alpha: 0.42 * hint,
                                                        ),
                                                    blurRadius: 8 * hint,
                                                  ),
                                                ]
                                              : null,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        '上滑翻面 · $whisperCount',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: ThemeTypography.monoMetaStyle(
                                          color: theme.textPrimary.withValues(
                                            alpha: (0.85 + 0.15 * hint).clamp(
                                              0.0,
                                              1.0,
                                            ),
                                          ),
                                          fontSize: 10.8,
                                          letterSpacing: 0.7,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 呼吸星芒微光心动计数徽章。
class BreathingSparkleBadge extends StatefulWidget {
  const BreathingSparkleBadge({
    super.key,
    required this.hearts,
    required this.theme,
    required this.onTap,
    this.embeddedInGlass = false,
  });

  final int hearts;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;
  final bool embeddedInGlass;

  @override
  State<BreathingSparkleBadge> createState() => _BreathingSparkleBadgeState();
}

class _BreathingSparkleBadgeState extends State<BreathingSparkleBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _popCtrl;
  late final Animation<double> _popScale;

  @override
  void initState() {
    super.initState();
    _popCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    );
    _popScale = TweenSequence<double>(<TweenSequenceItem<double>>[
      TweenSequenceItem<double>(
        tween: Tween<double>(
          begin: 1.0,
          end: 1.22,
        ).chain(CurveTween(curve: Curves.easeOutCubic)),
        weight: 45,
      ),
      TweenSequenceItem<double>(
        tween: Tween<double>(
          begin: 1.22,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeOutBack)),
        weight: 55,
      ),
    ]).animate(_popCtrl);
  }

  @override
  void didUpdateWidget(covariant BreathingSparkleBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.hearts > oldWidget.hearts &&
        !MediaQuery.disableAnimationsOf(context)) {
      _popCtrl.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _popCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: '点亮心动微光，当前 ${widget.hearts} 次',
      onTap: widget.onTap,
      child: ScaleTransition(
        scale: _popScale,
        child: SpringPressable(
          onTap: widget.onTap,
          borderRadius: 999,
          rippleColor: widget.theme.accent,
          hapticCue: 'light_tap',
          feedbackStyle: SpringFeedbackStyle.ritual,
          child: widget.embeddedInGlass
              ? Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: widget.theme.surfaceSecondary.withValues(
                      alpha: widget.theme.isLight ? 0.72 : 0.78,
                    ),
                    border: Border.all(
                      color: widget.theme.cardBorderColor,
                      width: 0.6,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.auto_awesome,
                        size: 16,
                        color: widget.theme.accent,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '${widget.hearts}',
                        style: ThemeTypography.monoMetaStyle(
                          color: widget.theme.textPrimary,
                          fontSize: 12,
                          letterSpacing: 0.4,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                )
              : LiquidGlassContainer(
                  borderRadius: 999,
                  blurSigma: 0,
                  enableBlur: false,
                  fillColor: widget.theme.glassFillElevated,
                  theme: widget.theme,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.auto_awesome,
                        size: 16,
                        color: widget.theme.accent,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '${widget.hearts}',
                        style: ThemeTypography.monoMetaStyle(
                          color: widget.theme.textPrimary,
                          fontSize: 12,
                          letterSpacing: 0.4,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}

/// 更多操作弹窗中的单行菜单项。
class ViewerSheetActionTile extends StatelessWidget {
  const ViewerSheetActionTile({
    super.key,
    required this.icon,
    required this.label,
    required this.theme,
    required this.onTap,
    this.isDestructive = false,
  });

  final IconData icon;
  final String label;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;
  final bool isDestructive;

  @override
  Widget build(BuildContext context) {
    final Color fg = isDestructive ? theme.dangerColor : theme.textPrimary;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 20, color: fg),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.bodyStyle.copyWith(color: fg, fontSize: 15),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 极细迷你 3 柱声波律动指示器（用于纯净模式角落留声播放态与正面声波微钮）。
class MiniVoiceBarsIndicator extends StatefulWidget {
  const MiniVoiceBarsIndicator({
    super.key,
    required this.color,
    this.size = const Size(13, 11),
  });

  final Color color;
  final Size size;

  @override
  State<MiniVoiceBarsIndicator> createState() => _MiniVoiceBarsIndicatorState();
}

class _MiniVoiceBarsIndicatorState extends State<MiniVoiceBarsIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final AmbientRepeatGuard _repeatGuard;
  bool _ambientAllowed = false;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    _repeatGuard = AmbientRepeatGuard(
      idleTimeout: null,
      onPlaybackAllowedChanged: (allowed) {
        if (!mounted || _ambientAllowed == allowed) return;
        _ambientAllowed = allowed;
        _syncPlayback();
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _repeatGuard.updateFromContext(context);
    _syncPlayback();
  }

  void _syncPlayback() {
    if (!mounted) return;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    if (reduceMotion || !_ambientAllowed) {
      if (_ctrl.isAnimating) _ctrl.stop();
      _ctrl.value = 0.25;
    } else if (!_ctrl.isAnimating) {
      _ctrl.repeat();
    }
  }

  @override
  void dispose() {
    _repeatGuard.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (context, _) {
          return CustomPaint(
            size: widget.size,
            painter: _MiniThreeBarsPainter(
              color: widget.color,
              phase: _ctrl.value * math.pi * 2,
            ),
          );
        },
      ),
    );
  }
}

class _MiniThreeBarsPainter extends CustomPainter {
  const _MiniThreeBarsPainter({
    required this.color,
    required this.phase,
  });

  final Color color;
  final double phase;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    const barCount = 3;
    final double barW = (size.width / 5.4).clamp(1.8, 2.6);
    final double gap = (size.width - barW * barCount) / (barCount - 1);
    final double centerY = size.height * 0.5;
    const offsets = <double>[0.0, 2.1, 4.2];
    for (var i = 0; i < barCount; i++) {
      final double wave = 0.5 + 0.5 * math.sin(phase + offsets[i]);
      final double h = size.height * (0.32 + 0.66 * wave);
      final double x = i * (barW + gap);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, centerY - h * 0.5, barW, h),
          Radius.circular(barW * 0.5),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MiniThreeBarsPainter oldDelegate) {
    return oldDelegate.color != color || oldDelegate.phase != phase;
  }
}

/// 纯净模式角落极克制 7dp 呼吸微点（左下实况、右下留声），无大字块与重遮罩：
/// - 仅在纯净模式下且当前照片为实况或带有留声时挂载；
/// - 留声播放时右下圆点平滑柔化为极细迷你 3 柱声波律动。
class ViewerPureCornerBeacon extends StatefulWidget {
  const ViewerPureCornerBeacon({
    super.key,
    required this.semanticLabel,
    required this.dotColor,
    required this.isActive,
    required this.showMiniBarsWhenActive,
    required this.onTap,
  });

  final String semanticLabel;
  final Color dotColor;
  final bool isActive;
  final bool showMiniBarsWhenActive;
  final VoidCallback onTap;

  @override
  State<ViewerPureCornerBeacon> createState() => _ViewerPureCornerBeaconState();
}

class _ViewerPureCornerBeaconState extends State<ViewerPureCornerBeacon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _breathCtrl;
  late final AmbientRepeatGuard _repeatGuard;
  bool _ambientAllowed = false;

  @override
  void initState() {
    super.initState();
    _breathCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    );
    _repeatGuard = AmbientRepeatGuard(
      idleTimeout: const Duration(seconds: 5),
      onPlaybackAllowedChanged: (allowed) {
        if (!mounted || _ambientAllowed == allowed) return;
        _ambientAllowed = allowed;
        _syncBreath();
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _repeatGuard.updateFromContext(
      context,
      externalEnabled: !(widget.isActive && widget.showMiniBarsWhenActive),
    );
    _syncBreath();
  }

  @override
  void didUpdateWidget(covariant ViewerPureCornerBeacon oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool shouldBreath = !(widget.isActive && widget.showMiniBarsWhenActive);
    _repeatGuard.setExternalEnabled(shouldBreath);
    if (widget.isActive != oldWidget.isActive && shouldBreath) {
      _repeatGuard.poke();
    }
    _syncBreath();
  }

  void _syncBreath() {
    if (!mounted) return;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    final bool shouldBreath =
        _ambientAllowed &&
        tickerEnabled &&
        !reduceMotion &&
        !(widget.isActive && widget.showMiniBarsWhenActive);
    if (shouldBreath) {
      if (!_breathCtrl.isAnimating) {
        _breathCtrl.repeat(reverse: true);
      }
    } else if (_breathCtrl.isAnimating) {
      _breathCtrl.stop();
      _breathCtrl.value = 0.5;
    }
  }

  @override
  void dispose() {
    _repeatGuard.dispose();
    _breathCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool showBars = widget.isActive && widget.showMiniBarsWhenActive;
    final Color contrastRingColor = widget.dotColor.computeLuminance() > 0.45
        ? Colors.black.withValues(alpha: 0.36)
        : Colors.white.withValues(alpha: 0.56);
    return RepaintBoundary(
      child: Semantics(
        button: true,
        excludeSemantics: true,
        label: widget.semanticLabel,
        onTap: widget.onTap,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: SizedBox(
            width: 40,
            height: 40,
            child: Center(
              child: AnimatedSwitcher(
                duration: AppMotion.reduceMotionOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 180),
                child: showBars
                    ? MiniVoiceBarsIndicator(
                        key: const ValueKey<String>('pure_mini_bars'),
                        color: widget.dotColor,
                        size: const Size(13, 11),
                      )
                    : AnimatedBuilder(
                        key: const ValueKey<String>('pure_breath_dot'),
                        animation: _breathCtrl,
                        builder: (context, _) {
                          final double pulse = _breathCtrl.value;
                          final double alpha = widget.isActive
                              ? 0.96
                              : (0.56 + 0.36 * pulse);
                          return Container(
                            width: 8.6,
                            height: 8.6,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: widget.dotColor.withValues(alpha: alpha),
                              border: Border.all(
                                color: contrastRingColor,
                                width: 0.8,
                              ),
                              boxShadow: <BoxShadow>[
                                BoxShadow(
                                  color: widget.dotColor.withValues(
                                    alpha: widget.isActive ? 0.38 : 0.20 * pulse,
                                  ),
                                  blurRadius: widget.isActive ? 6 : 4,
                                  spreadRadius: widget.isActive ? 1.0 : 0.4,
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 真·绝对纯净模式动态播放微标：
/// - 静止看图态彻底不渲染（零黑圆点、零外阴影、100% 满屏纯照片）；
/// - 仅在正在播放实况或正在播放留声的瞬间，柔和浮现细线半透明 `LIVE` 微标或 3 根动态声波，
///   停止播放即彻底淡出归零。
class ViewerPurePlaybackIndicator extends StatelessWidget {
  const ViewerPurePlaybackIndicator({
    super.key,
    required this.theme,
    required this.isLivePlaying,
    required this.isVoicePlaying,
    this.onStopVoiceTap,
  });

  final AdaptivePhotoTheme theme;
  final bool isLivePlaying;
  final bool isVoicePlaying;
  final VoidCallback? onStopVoiceTap;

  @override
  Widget build(BuildContext context) {
    final bool active = isLivePlaying || isVoicePlaying;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Color fg = theme.isLight ? theme.textPrimary : Colors.white;
    final Color pillBg = theme.isLight
        ? Colors.white.withValues(alpha: 0.72)
        : const Color(0x66161412);
    final Color borderColor = fg.withValues(alpha: theme.isLight ? 0.16 : 0.22);

    Widget buildContent() {
      if (!active) {
        return const SizedBox.shrink(
          key: ValueKey<String>('pure_playback_idle'),
        );
      }
      if (isLivePlaying) {
        return IgnorePointer(
          key: const Key('viewer_pure_live_playing_indicator'),
          child: Semantics(
            liveRegion: true,
            label: '正在播放实况画面',
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: pillBg,
                border: Border.all(color: borderColor, width: 0.65),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.motion_photos_on_rounded,
                    size: 12,
                    color: fg.withValues(alpha: 0.86),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    'LIVE',
                    style: ThemeTypography.monoMetaStyle(
                      color: fg.withValues(alpha: 0.88),
                      fontSize: 10,
                      letterSpacing: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }
      return Semantics(
        key: const Key('viewer_pure_voice_playing_indicator'),
        button: true,
        excludeSemantics: true,
        label: '正在播放照片留声，轻点停止',
        onTap: onStopVoiceTap,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onStopVoiceTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: pillBg,
              border: Border.all(color: borderColor, width: 0.65),
            ),
            child: MiniVoiceBarsIndicator(
              key: const ValueKey<String>('pure_playing_voice_bars'),
              color: theme.accent,
              size: const Size(14, 11),
            ),
          ),
        ),
      );
    }

    return AnimatedSwitcher(
      duration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 180),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeOutCubic,
      child: buildContent(),
    );
  }
}
