import 'package:material_ui/material_ui.dart';

import '../../services/album_library_store.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../../widgets/optical_surface_card.dart';
import '../../widgets/spring_pressable.dart';

/// 首页「往年今日 / 相爱里程碑」单行紧凑液态玻璃时光胶囊：
/// - 展开态：1–3 张静帧叠层小缩略图（0 照片里程碑态为纪念日星芒微徽章）+ 文案 + 放映钮 + 收起钮；
/// - 折叠态：极简微型单行胶囊条，支持随时重新展开；
/// - 严守 320dp / 360dp + 1.4x 大字体零 `RenderFlex` 溢出。
class HomeMemoriesCapsule extends StatelessWidget {
  const HomeMemoriesCapsule({
    super.key,
    required this.payload,
    required this.dismissed,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.onTapCard,
    required this.onPlayTap,
    required this.onDismissTap,
    required this.onExpandTap,
  });

  final MemoriesCapsulePayload payload;
  final bool dismissed;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final VoidCallback onTapCard;
  final VoidCallback onPlayTap;
  final VoidCallback onDismissTap;
  final VoidCallback onExpandTap;

  IconData get _badgeIcon => switch (payload.kind) {
        MemoriesCapsuleKind.onThisDay => Icons.history_rounded,
        MemoriesCapsuleKind.milestone => Icons.auto_awesome_rounded,
        MemoriesCapsuleKind.combined => Icons.auto_awesome_rounded,
      };

  @override
  Widget build(BuildContext context) {
    if (dismissed) {
      return _buildCollapsedBar();
    }
    return _buildExpandedCard();
  }

  Widget _buildCollapsedBar() {
    return Semantics(
      button: true,
      label: '展开${payload.badgeLabel}，${payload.title}',
      child: SpringPressable(
        key: const Key('home_memories_capsule_collapsed'),
        onTap: onExpandTap,
        borderRadius: 999,
        pressedScale: 0.985,
        rippleColor: theme.accent,
        child: OpticalSurfaceCard(
          theme: theme,
          borderRadius: 999,
          compact: true,
          color: theme.cardSurfaceBg,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            children: <Widget>[
              Icon(_badgeIcon, size: 14, color: theme.accent),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  '${payload.badgeLabel} · ${payload.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: theme.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    '展开',
                    style: ThemeTypography.metaStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: theme.accent,
                    ),
                  ),
                  const SizedBox(width: 1),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: theme.accent,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildExpandedCard() {
    final hasPhotos = payload.entries.isNotEmpty;
    final subtitleText =
        payload.isLeapDayFallback && !payload.subtitle.contains('闰年记忆')
            ? '${payload.subtitle} · 2.29 · 闰年记忆'
            : payload.subtitle;

    return Semantics(
      container: true,
      label: '${payload.badgeLabel}，${payload.title}，$subtitleText',
      child: AnimatedSize(
        duration: AppMotion.quickSwitch,
        curve: AppMotion.switchCurve,
        child: OpticalSurfaceCard(
          key: const Key('home_memories_capsule'),
          theme: theme,
          borderRadius: 20,
          compact: true,
          color: theme.cardSurfaceBg,
          padding: const EdgeInsets.fromLTRB(12, 11, 10, 11),
          child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: hasPhotos ? onTapCard : null,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    hasPhotos
                        ? _buildThumbStack(payload.entries.take(3).toList())
                        : _buildMilestoneEmblem(),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Icon(_badgeIcon, size: 11.5, color: theme.accent),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  payload.badgeLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.eyebrowStyle.copyWith(
                                    fontSize: 10.5,
                                    letterSpacing: 0.9,
                                    color: theme.accent,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2.5),
                          Text(
                            payload.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.chapterQuoteStyle.copyWith(
                              fontSize: 14.5,
                              height: 1.24,
                              fontWeight: FontWeight.w500,
                              color: theme.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            subtitleText,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.secondaryMetaStyle.copyWith(
                              fontSize: 11.2,
                              height: 1.3,
                              color: theme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (hasPhotos) ...<Widget>[
                  Semantics(
                    button: true,
                    label: '放映时光胶囊回忆',
                    child: SpringPressable(
                      key: const Key('home_memories_capsule_play'),
                      onTap: onPlayTap,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      feedbackStyle: SpringFeedbackStyle.ritual,
                      child: SizedBox(
                        width: 40,
                        height: 40,
                        child: Center(
                          child: Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: theme.controlActiveBg,
                              boxShadow: <BoxShadow>[
                                BoxShadow(
                                  color: theme.accent.withValues(
                                    alpha: theme.isLight ? 0.22 : 0.30,
                                  ),
                                  blurRadius: 8,
                                  offset: const Offset(0, 2),
                                ),
                              ],
                            ),
                            child: Icon(
                              Icons.play_arrow_rounded,
                              size: 18,
                              color: theme.controlActiveFg,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Semantics(
                  button: true,
                  label: '收起时光胶囊',
                  child: SpringPressable(
                    key: const Key('home_memories_capsule_dismiss'),
                    onTap: onDismissTap,
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: SizedBox(
                      width: 40,
                      height: 40,
                      child: Center(
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: theme.dividerColor.withValues(
                              alpha: theme.isLight ? 0.55 : 0.38,
                            ),
                          ),
                          child: Icon(
                            Icons.keyboard_arrow_up_rounded,
                            size: 16,
                            color: theme.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      ),
    );
  }

  Widget _buildMilestoneEmblem() {
    return Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: theme.accent.withValues(alpha: theme.isLight ? 0.14 : 0.22),
        border: Border.all(
          color: theme.accent.withValues(alpha: 0.38),
          width: 0.7,
        ),
      ),
      child: Icon(
        Icons.auto_awesome_rounded,
        size: 19,
        color: theme.accent,
      ),
    );
  }

  Widget _buildThumbStack(List<LibraryPhotoEntry> previews) {
    const double thumbWidth = 30.0;
    const double thumbHeight = 38.0;
    const double overlapStep = 12.0;
    final double stackWidth =
        thumbWidth + (previews.length - 1) * overlapStep;

    return SizedBox(
      width: stackWidth,
      height: thumbHeight,
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          for (int i = previews.length - 1; i >= 0; i--)
            Positioned(
              left: i * overlapStep,
              top: 0,
              width: thumbWidth,
              height: thumbHeight,
              child: Container(
                padding: const EdgeInsets.all(1.5),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  color: theme.paperFrameBg,
                  border: Border.all(color: theme.cardBorderColor, width: 0.6),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: (theme.isLight
                              ? const Color(0xFF2F2A26)
                              : const Color(0xFF0E0D0C))
                          .withValues(
                        alpha: theme.isLight ? 0.08 : 0.28,
                      ),
                      blurRadius: 4,
                      offset: const Offset(0, 1.5),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6.5),
                  child: Image(
                    image: PhotoImageProviders.stillForTier(
                      previews[i].photo.assetPath,
                      tier: PhotoDecodeTier.microGrid,
                      logicalScreenWidth: screenWidth * 0.2,
                      devicePixelRatio: dpr,
                      isAnimated: previews[i].photo.isAnimatedImage,
                    ),
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    errorBuilder: (context, _, _) => ColoredBox(
                      color: theme.surfaceSecondary,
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
