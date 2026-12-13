import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

class CoViewVoiceSyncBar extends StatelessWidget {
  const CoViewVoiceSyncBar({
    super.key,
    required this.muted,
    required this.playing,
    required this.onToggle,
    required this.theme,
    this.onPauseResume,
    this.compact = false,
  });
  final bool muted;
  final bool playing;
  final VoidCallback onToggle;
  final AdaptivePhotoTheme theme;
  final VoidCallback? onPauseResume;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final label = muted ? '恢复本机伴音' : '本机伴音静音';
    final mute = Semantics(
      button: true,
      toggled: muted,
      label: label,
      child: Tooltip(
        message: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onToggle,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
            alignment: compact ? Alignment.center : null,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: theme.accent.withValues(alpha: .12),
                borderRadius: BorderRadius.circular(22),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (playing)
                      Icon(
                        Icons.graphic_eq_rounded,
                        size: 15,
                        color: theme.accent,
                      ),
                    Icon(
                      muted
                          ? Icons.volume_off_rounded
                          : Icons.volume_up_rounded,
                      size: 17,
                      color: theme.textPrimary,
                    ),
                    if (!compact)
                      Text(
                        muted ? ' 本机已静音' : ' 本机伴音静音',
                        style: TextStyle(
                          color: theme.textPrimary,
                          fontSize: 12,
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
    if (onPauseResume == null) return mute;
    return Wrap(
      alignment: WrapAlignment.center,
      children: [
        IconButton(
          onPressed: onPauseResume,
          tooltip: playing ? '暂停共听' : '继续共听',
          icon: Icon(
            playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            color: theme.accent,
          ),
        ),
        mute,
      ],
    );
  }
}
