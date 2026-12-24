import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../utils/scoped_photo_visibility_notifier.dart';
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
    this.suppressShadow = false,
    AlignmentGeometry? imageAlignment,
  }) : _explicitImageAlignment = imageAlignment;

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
  final bool suppressShadow;
  final AlignmentGeometry? _explicitImageAlignment;

  /// 防重复在途记录与节流冷却，避免同帧或频繁重建反复触发缺失同步图补拉。
  static final Set<String> _pendingMissingBlobSchedules = <String>{};
  static final Map<String, int> _lastMissingBlobNotifyMs = <String, int>{};
  static const int _missingBlobNotifyThrottleMs = 400;

  @visibleForTesting
  static void resetMissingBlobNotifyThrottleForTesting() {
    _pendingMissingBlobSchedules.clear();
    _lastMissingBlobNotifyMs.clear();
  }

  static void _scheduleMissingSyncBlobNotify(
    BuildContext context,
    String assetPath,
  ) {
    final key = PhotoImageProviders.extractSyncBlobKey(assetPath);
    if (key == null) return;
    if (_pendingMissingBlobSchedules.contains(key)) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final lastMs = _lastMissingBlobNotifyMs[key];
    if (lastMs != null && nowMs - lastMs < _missingBlobNotifyThrottleMs) {
      return;
    }
    _pendingMissingBlobSchedules.add(key);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingMissingBlobSchedules.remove(key);
      if (!context.mounted) return;
      final currentEffective = PhotoImageProviders.resolveEffectivePath(
        assetPath,
      );
      if (!currentEffective.startsWith(PhotoImageProviders.syncBlobScheme)) {
        return;
      }
      final fireMs = DateTime.now().millisecondsSinceEpoch;
      if (_lastMissingBlobNotifyMs.length >= 256) {
        _lastMissingBlobNotifyMs.clear();
      }
      _lastMissingBlobNotifyMs[key] = fireMs;
      PhotoImageProviders.notifyMissingSyncBlob(assetPath);
    });
  }

  AlignmentGeometry get imageAlignment =>
      _explicitImageAlignment ?? photo.smartAlignment;

  @override
  Widget build(BuildContext context) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final bool hideShadow = suppressShadow ||
        lightweight ||
        theme.usesHardEditorialOutline ||
        theme.pack.shadowStrength <= 0.01;
    final AdaptivePhotoTheme? photoTheme =
        (lightweight || hideShadow) ? null : AdaptivePhotoTheme.fromPhoto(photo);
    final effectiveAccent = rippleColor ?? theme.accent;
    final placeholderSurface =
        photoTheme?.surfaceSecondary ?? theme.surfaceSecondary;
    final innerHighlight =
        photoTheme?.innerHighlightColor ?? theme.innerHighlightColor;

    final bool isSyncBlob =
        PhotoImageProviders.extractSyncBlobKey(photo.assetPath) != null;

    Widget buildStaticImage(ImageProvider activeProvider, {bool pendingBlob = false}) {
      if (pendingBlob) {
        return ColoredBox(
          key: ValueKey<String>('sync_blob_pending_${photo.id}'),
          color: placeholderSurface,
          child: Center(
            child: Icon(
              Icons.cloud_download_outlined,
              color: theme.textSecondary.withValues(alpha: 0.62),
              size: 20,
            ),
          ),
        );
      }
      return Image(
        image: activeProvider,
        fit: BoxFit.cover,
        alignment: imageAlignment,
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
    }

    Widget imageCore;
    if (isSyncBlob) {
      final double logicalScreenWidth = MediaQuery.sizeOf(context).width;
      final double devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
      imageCore = ValueListenableBuilder<int>(
        valueListenable: PhotoImageProviders.syncBlobRevision,
        builder: (context, _, _) {
          final String effectivePath = PhotoImageProviders.resolveEffectivePath(
            photo.assetPath,
          );
          final bool pendingBlob =
              effectivePath.startsWith(PhotoImageProviders.syncBlobScheme);
          if (pendingBlob) {
            _scheduleMissingSyncBlobNotify(context, photo.assetPath);
          }
          final ImageProvider resolvedProvider = pendingBlob
              ? provider
              : PhotoImageProviders.sharedGridTile(
                  photo.assetPath,
                  logicalScreenWidth: logicalScreenWidth,
                  devicePixelRatio: devicePixelRatio,
                  isAnimated: photo.isAnimatedImage,
                  sha256: photo.sha256,
                );
          return AnimatedSwitcher(
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 220),
            switchInCurve: Curves.easeOutCubic,
            layoutBuilder: (currentChild, previousChildren) => Stack(
              fit: StackFit.passthrough,
              alignment: Alignment.center,
              children: <Widget>[
                ...previousChildren,
                ?currentChild,
              ],
            ),
            child: KeyedSubtree(
              key: ValueKey<String>(
                'gallery_card_sync_${photo.id}_${pendingBlob ? 'pending' : effectivePath}',
              ),
              child: buildStaticImage(
                resolvedProvider,
                pendingBlob: pendingBlob,
              ),
            ),
          );
        },
      );
    } else {
      imageCore = buildStaticImage(provider);
    }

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
        boxShadow: hideShadow
            ? const <BoxShadow>[]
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
            if (photo.isMotion)
              Positioned(
                top: borderRadius <= 9 ? 5 : 7,
                left: borderRadius <= 9 ? 5 : 7,
                right: selectionMode ? 34 : (borderRadius <= 9 ? 5 : 7),
                child: IgnorePointer(
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: _GalleryMotionBadge(
                        photo: photo,
                        compact: borderRadius <= 9,
                      ),
                    ),
                  ),
                ),
              ),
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
                    color: const Color(0x8A161311),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.20),
                      width: 0.5,
                    ),
                  ),
                  child: Text(
                    badgeText!,
                    style: ThemeTypography.monoMetaStyle(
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
                  duration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 180),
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
      final listenable = hiddenPhotoIdListenable!;
      if (listenable is ScopedPhotoVisibilityNotifier) {
        cardBody = ValueListenableBuilder<bool>(
          valueListenable: listenable.listenableFor(photo.id),
          builder: (context, isVisible, child) {
            return Visibility(
              visible: isVisible,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: child!,
            );
          },
          child: cardBody,
        );
      } else {
        cardBody = ValueListenableBuilder<String?>(
          valueListenable: listenable,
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
    }

    final String semanticDesc = selectionMode
        ? '${isSelected ? '已选中' : '未选中'}照片${photo.caption.isNotEmpty ? '，${photo.caption}' : ''}'
        : '照片${photo.caption.isNotEmpty ? '，${photo.caption}' : ''}${photo.dateLabel.isNotEmpty ? '，${photo.dateLabel}' : ''}';

    return RepaintBoundary(
      child: Semantics(
        button: true,
        selected: selectionMode ? isSelected : null,
        excludeSemantics: true,
        label: semanticDesc,
        onTap: onTap,
        onLongPress: onLongPress,
        child: AnimatedScale(
          scale: selectionMode && isSelected ? 0.94 : 1.0,
          duration: reduceMotion ? Duration.zero : AppMotion.quickSwitch,
          curve: AppMotion.switchCurve,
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
      ),
    );
  }
}

class _GalleryMotionBadge extends StatelessWidget {
  const _GalleryMotionBadge({
    required this.photo,
    required this.compact,
  });

  final PhotoItem photo;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final isLive = photo.isLivePhoto;
    final label = photo.motionBadgeLabel ?? (isLive ? 'LIVE' : 'GIF');
    return Container(
      key: ValueKey<String>('motion_badge_${photo.id}'),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 4.5 : 6,
        vertical: compact ? 2 : 2.5,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: const Color(0x7A161412),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.22),
          width: 0.5,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            isLive
                ? Icons.motion_photos_on_rounded
                : Icons.gif_box_outlined,
            size: compact ? 9.5 : 11,
            color: Colors.white.withValues(alpha: 0.94),
          ),
          SizedBox(width: compact ? 2 : 3),
          Text(
            label,
            maxLines: 1,
            textScaler: TextScaler.noScaling,
            style: TextStyle(
              fontSize: compact ? 8.2 : 9.2,
              fontWeight: FontWeight.w600,
              height: 1.05,
              letterSpacing: 0.55,
              color: Colors.white.withValues(alpha: 0.94),
            ),
          ),
        ],
      ),
    );
  }
}
