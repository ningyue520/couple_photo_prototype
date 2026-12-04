import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/spring_pressable.dart';

/// 全屏看图顶部悬浮透明栏（返回 / 翻回正面、动态控制胶囊、页码与更多操作）。
class ViewerTopOverlayBar extends StatelessWidget {
  const ViewerTopOverlayBar({
    super.key,
    required this.visible,
    required this.isFlipped,
    required this.indexText,
    required this.theme,
    required this.onBackTap,
    required this.onMoreTap,
    this.motionBadgeLabel,
    this.isMotionPlaying = false,
    this.showMotionSoundToggle = false,
    this.motionSoundEnabled = false,
    this.onMotionToggleTap,
    this.onMotionSoundTap,
  });

  final bool visible;
  final bool isFlipped;
  final String indexText;
  final AdaptivePhotoTheme theme;
  final VoidCallback onBackTap;
  final VoidCallback onMoreTap;
  final String? motionBadgeLabel;
  final bool isMotionPlaying;
  final bool showMotionSoundToggle;
  final bool motionSoundEnabled;
  final VoidCallback? onMotionToggleTap;
  final VoidCallback? onMotionSoundTap;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1.0 : 0.0,
        duration: const Duration(milliseconds: 180),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
            child: Row(
              children: <Widget>[
                Semantics(
                  button: true,
                  excludeSemantics: true,
                  label: isFlipped ? '翻回正面' : '返回相册',
                  child: Tooltip(
                    message: '返回',
                    child: SpringPressable(
                      onTap: onBackTap,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: LiquidGlassContainer(
                        borderRadius: 999,
                        blurSigma: 0,
                        enableBlur: false,
                        fillColor: theme.glassFillElevated,
                        theme: theme,
                        padding: const EdgeInsets.all(10),
                        child: Icon(
                          Icons.arrow_back_ios_new_rounded,
                          size: 18,
                          color: theme.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
                if (!isFlipped) ...<Widget>[
                  const SizedBox(width: 8),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            if (motionBadgeLabel != null &&
                                onMotionToggleTap != null) ...<Widget>[
                              _ViewerMotionCapsule(
                                key: const Key('viewer_motion_toggle_btn'),
                                label: motionBadgeLabel!,
                                isPlaying: isMotionPlaying,
                                theme: theme,
                                onTap: onMotionToggleTap!,
                              ),
                              if (showMotionSoundToggle &&
                                  onMotionSoundTap != null) ...<Widget>[
                                const SizedBox(width: 6),
                                _ViewerMotionSoundButton(
                                  key: const Key('viewer_motion_sound_btn'),
                                  soundEnabled: motionSoundEnabled,
                                  theme: theme,
                                  onTap: onMotionSoundTap!,
                                ),
                              ],
                              const SizedBox(width: 8),
                            ],
                            LiquidGlassContainer(
                              borderRadius: 999,
                              blurSigma: 0,
                              enableBlur: false,
                              fillColor: theme.glassFillElevated,
                              theme: theme,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 6.5,
                              ),
                              child: Text(
                                indexText,
                                style: AppTheme.eyebrowStyle.copyWith(
                                  fontSize: 11.5,
                                  letterSpacing: 1.4,
                                  color: theme.textPrimary,
                                  fontFeatures: ThemeTypography.tabularFigures,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            SpringPressable(
                              onTap: onMoreTap,
                              borderRadius: 999,
                              rippleColor: theme.accent,
                              child: Semantics(
                                button: true,
                                excludeSemantics: true,
                                label: '更多操作',
                                child: Tooltip(
                                  message: '更多操作',
                                  child: LiquidGlassContainer(
                                    borderRadius: 999,
                                    blurSigma: 0,
                                    enableBlur: false,
                                    fillColor: theme.glassFillElevated,
                                    theme: theme,
                                    padding: const EdgeInsets.all(9.5),
                                    child: Icon(
                                      Icons.more_horiz_rounded,
                                      size: 19,
                                      color: theme.textPrimary,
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
    );
  }
}

/// 顶部液态玻璃动态控制胶囊（LIVE / GIF 播放状态指示与重播/暂停开关）。
class _ViewerMotionCapsule extends StatefulWidget {
  const _ViewerMotionCapsule({
    super.key,
    required this.label,
    required this.isPlaying,
    required this.theme,
    required this.onTap,
  });

  final String label;
  final bool isPlaying;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  State<_ViewerMotionCapsule> createState() => _ViewerMotionCapsuleState();
}

class _ViewerMotionCapsuleState extends State<_ViewerMotionCapsule>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  late final Animation<double> _pulseScale;
  late final Animation<double> _pulseGlow;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    );
    _pulseScale = TweenSequence<double>(<TweenSequenceItem<double>>[
      TweenSequenceItem<double>(
        tween: Tween<double>(
          begin: 0.85,
          end: 1.25,
        ).chain(CurveTween(curve: Curves.easeOutCubic)),
        weight: 45,
      ),
      TweenSequenceItem<double>(
        tween: Tween<double>(
          begin: 1.25,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeInOutCubic)),
        weight: 55,
      ),
    ]).animate(_pulseCtrl);
    _pulseGlow = TweenSequence<double>(<TweenSequenceItem<double>>[
      TweenSequenceItem<double>(
        tween: Tween<double>(begin: 0.35, end: 1.0),
        weight: 45,
      ),
      TweenSequenceItem<double>(
        tween: Tween<double>(begin: 1.0, end: 0.72),
        weight: 55,
      ),
    ]).animate(_pulseCtrl);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.isPlaying &&
        !AppMotion.reduceMotionOf(context) &&
        !_pulseCtrl.isAnimating &&
        _pulseCtrl.value == 0.0) {
      _pulseCtrl.forward(from: 0.0);
    }
  }

  @override
  void didUpdateWidget(covariant _ViewerMotionCapsule oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying && !oldWidget.isPlaying) {
      if (!AppMotion.reduceMotionOf(context)) {
        _pulseCtrl.forward(from: 0.0);
      } else {
        _pulseCtrl.value = 1.0;
      }
    } else if (!widget.isPlaying && oldWidget.isPlaying) {
      _pulseCtrl.stop();
      _pulseCtrl.value = 0.0;
    }
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final playing = widget.isPlaying;
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: playing ? '暂停${widget.label}动态播放' : '重播${widget.label}动态效果',
      child: SpringPressable(
        onTap: widget.onTap,
        borderRadius: 999,
        rippleColor: theme.accent,
        hapticCue: 'light_tap',
        child: LiquidGlassContainer(
          borderRadius: 999,
          blurSigma: 0,
          enableBlur: false,
          fillColor: playing ? theme.glassFillElevated : theme.glassFill,
          theme: theme,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (playing) ...<Widget>[
                AnimatedBuilder(
                  animation: _pulseCtrl,
                  builder: (context, _) {
                    final double glow =
                        _pulseCtrl.value > 0 ? _pulseGlow.value : 0.72;
                    final double dotScale =
                        _pulseCtrl.value > 0 ? _pulseScale.value : 1.0;
                    return SizedBox(
                      width: 11,
                      height: 11,
                      child: Center(
                        child: Transform.scale(
                          scale: dotScale,
                          child: Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: theme.accent.withValues(
                                alpha: (0.24 * glow).clamp(0.0, 1.0),
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Container(
                              width: 5.5,
                              height: 5.5,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: theme.accent,
                                boxShadow: <BoxShadow>[
                                  BoxShadow(
                                    color: theme.accent.withValues(
                                      alpha: (0.65 * glow).clamp(0.0, 1.0),
                                    ),
                                    blurRadius: 6,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(width: 5),
              ] else ...<Widget>[
                Icon(
                  Icons.play_arrow_rounded,
                  size: 13,
                  color: theme.textPrimary.withValues(alpha: 0.88),
                ),
                const SizedBox(width: 3),
              ],
              Text(
                widget.label,
                textScaler: TextScaler.noScaling,
                style: AppTheme.eyebrowStyle.copyWith(
                  fontSize: 10.5,
                  letterSpacing: 1.2,
                  fontWeight: FontWeight.w600,
                  color: playing
                      ? theme.textPrimary
                      : theme.textPrimary.withValues(alpha: 0.88),
                ),
              ),
              if (playing) ...<Widget>[
                const SizedBox(width: 3),
                Icon(
                  Icons.pause_rounded,
                  size: 12,
                  color: theme.textSecondary,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 顶部实况原声静音/开启极简液态玻璃喇叭按钮。
class _ViewerMotionSoundButton extends StatelessWidget {
  const _ViewerMotionSoundButton({
    super.key,
    required this.soundEnabled,
    required this.theme,
    required this.onTap,
  });

  final bool soundEnabled;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: soundEnabled ? '关闭实况原声' : '开启实况原声',
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 999,
        rippleColor: theme.accent,
        hapticCue: 'light_tap',
        child: LiquidGlassContainer(
          borderRadius: 999,
          blurSigma: 0,
          enableBlur: false,
          fillColor: soundEnabled ? theme.glassFillElevated : theme.glassFill,
          theme: theme,
          padding: const EdgeInsets.all(6),
          child: Icon(
            soundEnabled ? Icons.volume_up_rounded : Icons.volume_off_rounded,
            size: 15,
            color: soundEnabled
                ? theme.accent
                : theme.textPrimary.withValues(alpha: 0.82),
          ),
        ),
      ),
    );
  }
}

/// 全屏看图底部悬浮信息岛（自适应渐变、短句地点、心动呼吸徽章与上滑翻面引导）。
class ViewerBottomOverlayBar extends StatelessWidget {
  const ViewerBottomOverlayBar({
    super.key,
    required this.visible,
    required this.photo,
    required this.whisperCount,
    required this.extraHeartListenable,
    required this.heartButtonKey,
    required this.theme,
    required this.onHeartTap,
    required this.onFlipToBackTap,
    this.flipHintAnimation,
  });

  final bool visible;
  final PhotoItem photo;
  final int whisperCount;
  final ValueListenable<int> extraHeartListenable;
  final GlobalKey heartButtonKey;
  final AdaptivePhotoTheme theme;
  final VoidCallback onHeartTap;
  final VoidCallback onFlipToBackTap;
  final ValueListenable<double>? flipHintAnimation;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1.0 : 0.0,
        duration: const Duration(milliseconds: 180),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                LiquidGlassContainer(
                  theme: theme,
                  borderRadius: 20,
                  blurSigma: 10,
                  fillColor: theme.glassFillElevated,
                  padding: const EdgeInsets.fromLTRB(15, 11, 12, 11),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              '${photo.timeLabel} · ${photo.caption}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.captionLightStyle.copyWith(
                                fontSize: 14,
                                height: 1.25,
                                color: theme.textPrimary,
                                fontFeatures: ThemeTypography.tabularFigures,
                              ),
                            ),
                            const SizedBox(height: 2.5),
                            Text(
                              '${photo.location} · ${photo.weatherTag}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 11.5,
                                height: 1.25,
                                color: theme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      ValueListenableBuilder<int>(
                        valueListenable: extraHeartListenable,
                        builder: (context, extra, _) {
                          return BreathingSparkleBadge(
                            key: heartButtonKey,
                            hearts: photo.initialHearts + extra,
                            theme: theme,
                            onTap: onHeartTap,
                          );
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Semantics(
                  button: true,
                  excludeSemantics: true,
                  label: '上滑翻面查看悄悄话',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onFlipToBackTap,
                    child: AnimatedBuilder(
                      animation: flipHintAnimation ?? const AlwaysStoppedAnimation<double>(0.0),
                      builder: (context, _) {
                        final double hint =
                            (flipHintAnimation?.value ?? 0.0).clamp(0.0, 1.0);
                        return Transform.translate(
                          offset: Offset(0, -4.0 * hint),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.glassFill,
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: 0.6,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Container(
                                  width: 20 + 4 * hint,
                                  height: 2.0 + 0.6 * hint,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(99),
                                    color: theme.accent.withValues(
                                      alpha: (0.72 + 0.28 * hint).clamp(0.0, 1.0),
                                    ),
                                    boxShadow: hint > 0.02
                                        ? <BoxShadow>[
                                            BoxShadow(
                                              color: theme.accent.withValues(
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
                                  '上滑翻面 ($whisperCount)',
                                  style: AppTheme.secondaryMetaStyle.copyWith(
                                    fontSize: 11,
                                    letterSpacing: 0.9,
                                    color: theme.textPrimary.withValues(
                                      alpha: (0.85 + 0.15 * hint).clamp(0.0, 1.0),
                                    ),
                                    fontFeatures: ThemeTypography.tabularFigures,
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
  });

  final int hearts;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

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
      child: ScaleTransition(
        scale: _popScale,
        child: SpringPressable(
          onTap: widget.onTap,
          borderRadius: 999,
          rippleColor: widget.theme.accent,
          hapticCue: 'light_tap',
          feedbackStyle: SpringFeedbackStyle.ritual,
          child: LiquidGlassContainer(
            borderRadius: 999,
            blurSigma: 0,
            enableBlur: false,
            fillColor: widget.theme.glassFillElevated,
            theme: widget.theme,
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(Icons.auto_awesome, size: 16, color: widget.theme.accent),
                const SizedBox(width: 5),
                Text(
                  '${widget.hearts}',
                  style: AppTheme.eyebrowStyle.copyWith(
                    fontSize: 12,
                    letterSpacing: 0.6,
                    color: widget.theme.textPrimary,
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
    final Color fg = isDestructive
        ? (theme.isLight ? const Color(0xFFB3394A) : const Color(0xFFFF8F9B))
        : theme.textPrimary;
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
