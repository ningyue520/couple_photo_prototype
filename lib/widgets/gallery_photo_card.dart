import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../theme/app_theme.dart';
import 'spring_pressable.dart';

/// 高定摄影画廊照片卡片：
/// - 自带同色系环境光漫反射阴影（Colored Ambient Shadow）
/// - 0.5px 极细内高光折射边
/// - 支持零重影转场期间自动隐藏原图占位（[hiddenPhotoIdListenable]）
/// - 支持多选管理态微缩 `0.94x` + 主题色光环选中角标
class GalleryPhotoCard extends StatelessWidget {
  const GalleryPhotoCard({
    super.key,
    required this.photo,
    required this.provider,
    required this.theme,
    required this.onTap,
    this.onLongPress,
    this.sourceKey,
    this.hiddenPhotoIdListenable,
    this.borderRadius = 12.0,
    this.aspectRatio,
    this.selectionMode = false,
    this.isSelected = false,
    this.badgeText,
    this.overlayBottomLeft,
    this.rippleColor,
    this.lightweight = false,
  });

  final PhotoItem photo;
  final ImageProvider provider;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final GlobalKey? sourceKey;
  final ValueListenable<String?>? hiddenPhotoIdListenable;
  final double borderRadius;
  final double? aspectRatio;
  final bool selectionMode;
  final bool isSelected;
  final String? badgeText;
  final Widget? overlayBottomLeft;
  final Color? rippleColor;
  final bool lightweight;

  @override
  Widget build(BuildContext context) {
    final AdaptivePhotoTheme? photoTheme =
        lightweight ? null : AdaptivePhotoTheme.fromPhoto(photo);
    final effectiveAccent = rippleColor ?? theme.accent;
    final placeholderSurface =
        photoTheme?.surfaceSecondary ?? theme.surfaceSecondary;
    final innerHighlight =
        photoTheme?.innerHighlightColor ?? theme.innerHighlightColor;

    Widget imageCore = Image(
      image: provider,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (context, _, _) => ColoredBox(
        color: placeholderSurface,
        child: Icon(
          Icons.broken_image_outlined,
          color: theme.textSecondary,
          size: 22,
        ),
      ),
    );

    if (aspectRatio != null) {
      imageCore = AspectRatio(
        aspectRatio: aspectRatio!,
        child: imageCore,
      );
    }

    Widget cardBody = Container(
      key: sourceKey,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        boxShadow: lightweight
            ? <BoxShadow>[
                BoxShadow(
                  color: Colors.black.withValues(
                    alpha: theme.isLight ? 0.08 : 0.22,
                  ),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ]
            : <BoxShadow>[
                BoxShadow(
                  color: photoTheme!.photoAmbientGlowColor,
                  blurRadius: 24,
                  spreadRadius: -4,
                  offset: const Offset(0, 12),
                ),
                BoxShadow(
                  color: Colors.black.withValues(
                    alpha: theme.isLight ? 0.10 : 0.30,
                  ),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: Stack(
          fit: aspectRatio != null ? StackFit.loose : StackFit.expand,
          children: <Widget>[
            imageCore,
            if (overlayBottomLeft != null) ...<Widget>[
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 44,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[
                          Colors.transparent,
                          Colors.black.withValues(alpha: 0.44),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 8,
                bottom: 6,
                right: 8,
                child: overlayBottomLeft!,
              ),
            ],
            if (badgeText != null)
              Positioned(
                left: 8,
                bottom: 8,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: const Color(0x8A11131A),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.20),
                      width: 0.5,
                    ),
                  ),
                  child: Text(
                    badgeText!,
                    style: AppTheme.eyebrowStyle.copyWith(
                      fontSize: 10,
                      height: 1.15,
                      letterSpacing: 1.0,
                      color: Colors.white.withValues(alpha: 0.96),
                    ),
                  ),
                ),
              ),
            // 0.5px 内高光折射描边
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(borderRadius),
                    border: Border.all(
                      color: isSelected ? effectiveAccent : innerHighlight,
                      width: isSelected ? 2.2 : 0.6,
                    ),
                  ),
                ),
              ),
            ),
            if (selectionMode)
              Positioned(
                top: 8,
                right: 8,
                child: AnimatedScale(
                  scale: isSelected ? 1.0 : 0.9,
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutBack,
                  child: Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isSelected
                          ? effectiveAccent
                          : Colors.black.withValues(alpha: 0.36),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.88),
                        width: 1.5,
                      ),
                    ),
                    child: isSelected
                        ? Icon(
                            Icons.check_rounded,
                            size: 15,
                            color: theme.onAccent,
                          )
                        : null,
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    if (hiddenPhotoIdListenable != null) {
      cardBody = ValueListenableBuilder<String?>(
        valueListenable: hiddenPhotoIdListenable!,
        builder: (context, hiddenId, child) {
          return Visibility(
            visible: hiddenId != photo.id,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: child!,
          );
        },
        child: cardBody,
      );
    }

    return RepaintBoundary(
      child: AnimatedScale(
        scale: selectionMode && isSelected ? 0.94 : 1.0,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        child: GestureDetector(
          onLongPress: onLongPress,
          child: SpringPressable(
            onTap: onTap,
            borderRadius: borderRadius,
            rippleColor: effectiveAccent,
            child: cardBody,
          ),
        ),
      ),
    );
  }
}
