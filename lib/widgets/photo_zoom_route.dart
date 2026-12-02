import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';

typedef PhotoRectResolver = Rect? Function(String photoId);

/// 单图层零重影转场会话句柄：
/// 负责在看图页切页或跟手拖拽退场时实时同步当前激活照片、视觉矩形与自适应配色。
class PhotoZoomHandle {
  PhotoZoomHandle({
    required this.initialPhoto,
    required this.initialProvider,
    required this.sourceRadius,
  })  : activePhoto = initialPhoto,
        activeProvider = initialProvider;

  final PhotoItem initialPhoto;
  final ImageProvider initialProvider;
  final double sourceRadius;

  PhotoItem activePhoto;
  ImageProvider activeProvider;
  Rect? departureVisualRect;
  double? activeAspectRatio;
}

/// 单图层源位矩形展开/归位看图路由（数学上保证任意帧屏幕只绘制一张图，彻底消除重影）。
class PhotoZoomRoute extends PageRoute<void> {
  PhotoZoomRoute({
    required this.handle,
    required this.resolveSourceRect,
    required this.hiddenPhotoIdNotifier,
    required this.pageBuilder,
  });

  final PhotoZoomHandle handle;
  final PhotoRectResolver resolveSourceRect;
  final ValueNotifier<String?> hiddenPhotoIdNotifier;
  final Widget Function(
    BuildContext context,
    Animation<double> animation,
    ValueNotifier<bool> hideViewerPhotoNotifier,
  ) pageBuilder;

  final ValueNotifier<bool> _hideViewerPhoto = ValueNotifier<bool>(true);
  Rect? _cachedSourceRect;
  Rect? _frozenDepartureRect;

  @override
  bool get opaque => false;

  @override
  bool get barrierDismissible => false;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 280);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 260);

  @override
  TickerFuture didPush() {
    hiddenPhotoIdNotifier.value = handle.activePhoto.id;
    _hideViewerPhoto.value = true;
    return super.didPush();
  }

  @override
  bool didPop(void result) {
    _frozenDepartureRect = handle.departureVisualRect;
    hiddenPhotoIdNotifier.value = handle.activePhoto.id;
    _hideViewerPhoto.value = true;
    return super.didPop(result);
  }

  @override
  void dispose() {
    if (hiddenPhotoIdNotifier.value == handle.activePhoto.id ||
        hiddenPhotoIdNotifier.value == handle.initialPhoto.id) {
      hiddenPhotoIdNotifier.value = null;
    }
    _hideViewerPhoto.dispose();
    super.dispose();
  }

  void _syncVisibilityFlags(AnimationStatus status) {
    final bool isAnimating = status == AnimationStatus.forward ||
        status == AnimationStatus.reverse;
    if (_hideViewerPhoto.value != isAnimating) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _hideViewerPhoto.value = isAnimating;
        if (status == AnimationStatus.completed) {
          hiddenPhotoIdNotifier.value = null;
        } else if (status == AnimationStatus.dismissed) {
          hiddenPhotoIdNotifier.value = null;
          _frozenDepartureRect = null;
        } else {
          hiddenPhotoIdNotifier.value = handle.activePhoto.id;
        }
      });
    } else if (status == AnimationStatus.dismissed &&
        hiddenPhotoIdNotifier.value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        hiddenPhotoIdNotifier.value = null;
      });
    }
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return pageBuilder(context, animation, _hideViewerPhoto);
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    _syncVisibilityFlags(animation.status);

    final media = MediaQuery.of(context);
    final screenSize = media.size;
    final reduceMotion = media.disableAnimations;

    if (reduceMotion) {
      if (animation.status == AnimationStatus.completed) {
        return child;
      }
      return FadeTransition(opacity: animation, child: child);
    }

    if (animation.status == AnimationStatus.completed) {
      return child;
    }

    final bool isReversing = animation.status == AnimationStatus.reverse ||
        animation.status == AnimationStatus.dismissed;
    final double rawT = animation.value.clamp(0.0, 1.0);
    final double ease = Curves.easeOutCubic.transform(rawT);

    // 实时获取源位矩形：展开时取初始位置，退场时追踪切页后的当前目标卡片位置
    final Rect? resolved = resolveSourceRect(handle.activePhoto.id);
    if (resolved != null) {
      _cachedSourceRect = resolved;
    }
    final Rect? targetSourceRect = resolved ?? _cachedSourceRect;

    final Rect screenTargetRect = computeContainedPhotoRect(
      screenSize: screenSize,
      photo: handle.activePhoto,
      aspectOverride: handle.activeAspectRatio,
    );

    final Rect fallbackCenterRect = targetSourceRect ??
        Rect.fromCenter(
          center: screenSize.center(Offset.zero),
          width: screenTargetRect.width * 0.84,
          height: screenTargetRect.height * 0.84,
        );

    final Rect fromRect =
        isReversing ? (_frozenDepartureRect ?? screenTargetRect) : screenTargetRect;

    Rect animRect;
    double animOpacity;
    double animRadius;

    if (!isReversing) {
      if (targetSourceRect != null) {
        animRect = Rect.lerp(targetSourceRect, screenTargetRect, ease)!;
        animRadius = handle.sourceRadius * (1.0 - ease);
        animOpacity = 1.0;
      } else {
        animRect = Rect.lerp(fallbackCenterRect, screenTargetRect, ease)!;
        animRadius = handle.sourceRadius * (1.0 - ease);
        animOpacity = ease;
      }
    } else {
      if (resolved != null) {
        animRect = Rect.lerp(resolved, fromRect, ease)!;
        animRadius = handle.sourceRadius * (1.0 - ease);
        animOpacity = 1.0;
      } else {
        final Rect outRect = Rect.fromCenter(
          center: fromRect.center,
          width: fromRect.width * 0.84,
          height: fromRect.height * 0.84,
        );
        animRect = Rect.lerp(outRect, fromRect, ease)!;
        animRadius = handle.sourceRadius * (1.0 - ease);
        animOpacity = ease;
      }
    }

    final photoTheme = AdaptivePhotoTheme.fromPhoto(handle.activePhoto);
    final ImageProvider activeImg = handle.activeProvider;
    final ImageProvider fallbackThumb = PhotoImageProviders.forTier(
      handle.activePhoto.assetPath,
      tier: PhotoDecodeTier.editorialCard,
      logicalScreenWidth: screenSize.width,
      devicePixelRatio: media.devicePixelRatio,
    );

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // 看图页自身的自适应流光背景与 UI 渐隐（内部主图已通过 _hideViewerPhoto 隐藏）
        Opacity(
          opacity: ease,
          child: child,
        ),
        // 唯一的一张飞行照片图层，确保零重影
        if (animOpacity > 0.005)
          Positioned.fromRect(
            rect: animRect,
            child: IgnorePointer(
              child: Opacity(
                opacity: animOpacity,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(animRadius),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: photoTheme.photoAmbientGlowColor,
                        blurRadius: 24 * (1.0 - ease) + 8,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(animRadius),
                    child: Image(
                      image: activeImg,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      frameBuilder: (context, imgChild, frame, wasSync) {
                        if (frame != null || wasSync) return imgChild;
                        return Image(
                          image: fallbackThumb,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 计算照片按 BoxFit.contain 在全屏中的标准显示矩形。
  static Rect computeContainedPhotoRect({
    required Size screenSize,
    required PhotoItem photo,
    double? aspectOverride,
  }) {
    final double ratio = aspectOverride ?? (photo.isLandscape ? 1.5 : 0.75);
    final double screenRatio =
        screenSize.width / math.max(1.0, screenSize.height);
    double w;
    double h;
    if (ratio >= screenRatio) {
      w = screenSize.width;
      h = w / math.max(0.2, ratio);
    } else {
      h = screenSize.height;
      w = h * ratio;
    }
    return Rect.fromCenter(
      center: Offset(screenSize.width * 0.5, screenSize.height * 0.5),
      width: w,
      height: h,
    );
  }
}
