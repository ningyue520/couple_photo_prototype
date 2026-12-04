import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';

/// V7.0 五维深度主题实体装裱相框：
/// 根据当前 [GalleryFrameStyle] 在「远看极简大气、近看满是讲究（15%–35% 克制存在感）」的尺度下，
/// 为照片提供 5 种有实质差异的装裱物理结构。
class FramedPhotoShell extends StatelessWidget {
  const FramedPhotoShell({
    super.key,
    required this.theme,
    required this.child,
    this.footer,
    this.borderRadius,
    this.photoRadius,
    this.framePadding,
    this.frameIndexLabel,
    this.compact = false,
  });

  final AdaptivePhotoTheme theme;
  final Widget child;
  final Widget? footer;
  final double? borderRadius;
  final double? photoRadius;
  final EdgeInsetsGeometry? framePadding;
  final String? frameIndexLabel;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final outerRadius = borderRadius ?? (compact ? 16.0 : pack.cardRadius);
    final innerRadius = photoRadius ?? (compact ? 11.0 : pack.photoRadius);
    final double pad = compact ? 5.0 : 9.0;
    final EdgeInsetsGeometry effectivePadding =
        framePadding ?? EdgeInsets.fromLTRB(pad, pad, pad, footer != null ? 0 : pad);

    Widget photoWindow = ClipRRect(
      borderRadius: BorderRadius.circular(innerRadius),
      child: Stack(
        fit: StackFit.passthrough,
        children: <Widget>[
          child,
          if (pack.frameStyle == GalleryFrameStyle.postcardTape && !compact)
            Positioned(
              top: 7,
              left: 7,
              child: IgnorePointer(
                child: Transform.rotate(
                  angle: -0.22,
                  child: Container(
                    width: 24,
                    height: 8,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(2),
                      color: Colors.white.withValues(alpha: 0.42),
                      border: Border.all(
                        color: pack.accent.withValues(alpha: 0.24),
                        width: 0.5,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (pack.frameStyle == GalleryFrameStyle.specimenDoubleLine)
            Positioned.fill(
              child: IgnorePointer(
                child: Padding(
                  padding: const EdgeInsets.all(3.5),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(
                        (innerRadius - 3.5).clamp(2.0, 24.0),
                      ),
                      border: Border.all(
                        color: pack.accent.withValues(alpha: 0.28),
                        width: 0.65,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (pack.frameStyle == GalleryFrameStyle.cinema35mm && !compact)
            Positioned(
              right: 9,
              bottom: 7,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4),
                    color: AppTheme.warmScrimDark.withValues(alpha: 0.58),
                  ),
                  child: Text(
                    frameIndexLabel != null
                        ? '35MM · $frameIndexLabel'
                        : '35MM FILM',
                    style: ThemeTypography.metaStyle(
                      color: pack.accent.withValues(alpha: 0.85),
                      fontSize: 9,
                      letterSpacing: 0.9,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
          if (pack.frameStyle == GalleryFrameStyle.galleryRecessedMat)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(innerRadius),
                    border: Border.all(
                      color: theme.textPrimary.withValues(alpha: 0.08),
                      width: 1.0,
                    ),
                  ),
                ),
              ),
            ),
          if (pack.frameStyle == GalleryFrameStyle.classicPaperBorder)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(innerRadius),
                    border: Border.all(
                      color: Colors.white.withValues(
                        alpha: theme.isLight ? 0.55 : 0.14,
                      ),
                      width: 0.6,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    if (pack.frameStyle == GalleryFrameStyle.galleryRecessedMat && !compact) {
      photoWindow = Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          photoWindow,
          Positioned(
            right: 4,
            bottom: -5,
            child: IgnorePointer(
              child: Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(1.5),
                  border: Border.all(
                    color: pack.accent.withValues(alpha: 0.45),
                    width: 0.9,
                  ),
                  color: pack.accent.withValues(alpha: 0.14),
                ),
              ),
            ),
          ),
        ],
      );
    }

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(outerRadius),
        color: theme.paperFrameBg,
        border: Border.all(
          color: pack.frameStyle == GalleryFrameStyle.specimenDoubleLine
              ? pack.accent.withValues(alpha: 0.24)
              : theme.cardBorderColor,
          width: pack.frameStyle == GalleryFrameStyle.galleryRecessedMat ? 0.8 : 0.7,
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: theme.subtleShadowColor,
            blurRadius: compact ? 14 : 24,
            spreadRadius: compact ? 0 : -2,
            offset: Offset(0, compact ? 5 : 11),
          ),
          if (!compact)
            BoxShadow(
              color: theme.photoAmbientGlowColor,
              blurRadius: 16,
              offset: const Offset(0, 5),
            ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: effectivePadding,
            child: photoWindow,
          ),
          ?footer,
        ],
      ),
    );
  }
}
