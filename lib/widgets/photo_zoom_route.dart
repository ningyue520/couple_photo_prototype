import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../theme/app_motion.dart';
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
        activeProvider = initialProvider {
    touchedPhotoIds.add(initialPhoto.id);
  }

  final PhotoItem initialPhoto;
  final ImageProvider initialProvider;
  final double sourceRadius;
  final Set<String> touchedPhotoIds = <String>{};

  PhotoItem activePhoto;
  ImageProvider activeProvider;
  Rect? departureVisualRect;
  Offset? departureVelocity;
  double? activeAspectRatio;
}

/// 单图层源位动态视口裁切展开/归位看图路由：
/// 1) 数学上保证任意帧屏幕只绘制一张图，彻底消除重影；
/// 2) 外层裁切框与内层完整画幅分别平滑插值，消除 1:1 网格进 16:9 / 9:20 异形图结尾 1 帧比例跳变；
/// 3) 缓存当前激活照片的主题色与兜底缩略图 Provider，零逐帧分配。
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
  Offset? _frozenDepartureVelocity;

  String? _cachedThemePhotoId;
  AdaptivePhotoTheme? _cachedPhotoTheme;
  String? _cachedThumbKey;
  ImageProvider? _cachedFallbackThumb;
  String? _cachedStillFlightKey;
  ImageProvider? _cachedStillFlightProvider;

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
  Duration get transitionDuration => AppMotion.zoomForward;

  @override
  Duration get reverseTransitionDuration => AppMotion.zoomReverse;

  bool get _isReduceMotion {
    if (WidgetsBinding
        .instance
        .platformDispatcher
        .accessibilityFeatures
        .disableAnimations) {
      return true;
    }
    final ctx = navigator?.context;
    if (ctx == null) return false;
    return AppMotion.reduceMotionOf(ctx);
  }

  @override
  TickerFuture didPush() {
    if (_isReduceMotion) {
      hiddenPhotoIdNotifier.value = null;
      _hideViewerPhoto.value = false;
    } else {
      handle.touchedPhotoIds.add(handle.activePhoto.id);
      hiddenPhotoIdNotifier.value = handle.activePhoto.id;
      _hideViewerPhoto.value = true;
    }
    return super.didPush();
  }

  @override
  bool didPop(void result) {
    _frozenDepartureRect = handle.departureVisualRect;
    _frozenDepartureVelocity = handle.departureVelocity;
    // 清理展开态缓存的旧源位矩形，确保跨图翻页退场时只认当前停留照片的真实坐标，绝不误飞回旧卡。
    _cachedSourceRect = null;
    if (_isReduceMotion) {
      hiddenPhotoIdNotifier.value = null;
      _hideViewerPhoto.value = false;
    } else {
      handle.touchedPhotoIds.add(handle.activePhoto.id);
      hiddenPhotoIdNotifier.value = handle.activePhoto.id;
      _hideViewerPhoto.value = true;
    }
    return super.didPop(result);
  }

  @override
  void dispose() {
    try {
      final currentHidden = hiddenPhotoIdNotifier.value;
      if (currentHidden != null &&
          (currentHidden == handle.activePhoto.id ||
              currentHidden == handle.initialPhoto.id ||
              handle.touchedPhotoIds.contains(currentHidden))) {
        hiddenPhotoIdNotifier.value = null;
      }
    } catch (_) {
      // 父组件提前销毁了 notifier 时安全忽略。
    }
    _hideViewerPhoto.dispose();
    super.dispose();
  }

  AdaptivePhotoTheme _resolveCachedTheme(PhotoItem photo) {
    if (_cachedThemePhotoId == photo.id && _cachedPhotoTheme != null) {
      return _cachedPhotoTheme!;
    }
    final resolved = AdaptivePhotoTheme.fromPhoto(photo);
    _cachedThemePhotoId = photo.id;
    _cachedPhotoTheme = resolved;
    return resolved;
  }

  ImageProvider _resolveCachedFallbackThumb(
    PhotoItem photo,
    double screenWidth,
    double dpr,
  ) {
    final key =
        '${photo.id}::${photo.assetPath}::${photo.isAnimatedImage}::${screenWidth.round()}::$dpr';
    if (_cachedThumbKey == key && _cachedFallbackThumb != null) {
      return _cachedFallbackThumb!;
    }
    final provider = PhotoImageProviders.stillForTier(
      photo.assetPath,
      tier: PhotoDecodeTier.editorialCard,
      logicalScreenWidth: screenWidth,
      devicePixelRatio: dpr,
      isAnimated: photo.isAnimatedImage,
    );
    _cachedThumbKey = key;
    _cachedFallbackThumb = provider;
    return provider;
  }

  ImageProvider _resolveCachedStillFlightImage(
    PhotoItem photo,
    double screenWidth,
    double dpr,
  ) {
    final key = '${photo.id}::${photo.assetPath}::${screenWidth.round()}::$dpr';
    if (_cachedStillFlightKey == key && _cachedStillFlightProvider != null) {
      return _cachedStillFlightProvider!;
    }
    final provider = PhotoImageProviders.stillFullScreen(
      photo.assetPath,
      logicalScreenWidth: screenWidth,
      devicePixelRatio: dpr,
    );
    _cachedStillFlightKey = key;
    _cachedStillFlightProvider = provider;
    return provider;
  }

  void _syncVisibilityFlags(AnimationStatus status, bool reduceMotion) {
    if (reduceMotion) {
      if (_hideViewerPhoto.value || hiddenPhotoIdNotifier.value != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _hideViewerPhoto.value = false;
          hiddenPhotoIdNotifier.value = null;
        });
      }
      return;
    }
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
          _frozenDepartureVelocity = null;
        } else {
          handle.touchedPhotoIds.add(handle.activePhoto.id);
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
    final media = MediaQuery.of(context);
    final screenSize = media.size;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    _syncVisibilityFlags(animation.status, reduceMotion);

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
    final double ease = AppMotion.switchCurve.transform(rawT);

    // 实时获取源位矩形：展开时取初始位置，退场时追踪切页后的当前目标卡片位置
    final Rect? resolved = resolveSourceRect(handle.activePhoto.id);
    if (resolved != null) {
      _cachedSourceRect = resolved;
    }
    final Rect? targetSourceRect = resolved ?? _cachedSourceRect;
    final double photoAspect = resolvePhotoAspect(
      handle.activePhoto,
      aspectOverride: handle.activeAspectRatio,
    );

    final Rect screenTargetRect = computeContainedPhotoRect(
      screenSize: screenSize,
      photo: handle.activePhoto,
      aspectOverride: photoAspect,
    );

    final Rect fallbackCenterRect = targetSourceRect ??
        Rect.fromCenter(
          center: screenSize.center(Offset.zero),
          width: screenTargetRect.width * 0.84,
          height: screenTargetRect.height * 0.84,
        );

    final Rect fromRect =
        isReversing ? (_frozenDepartureRect ?? screenTargetRect) : screenTargetRect;

    Rect clipRect;
    Rect imageRect;
    double animOpacity;
    double animRadius;

    if (!isReversing) {
      if (targetSourceRect != null) {
        final coveredSource =
            computeCoveredRectForSource(targetSourceRect, photoAspect);
        clipRect = Rect.lerp(targetSourceRect, screenTargetRect, ease)!;
        imageRect = Rect.lerp(coveredSource, screenTargetRect, ease)!;
        animRadius = handle.sourceRadius * (1.0 - ease);
        animOpacity = 1.0;
      } else {
        clipRect = Rect.lerp(fallbackCenterRect, screenTargetRect, ease)!;
        imageRect = clipRect;
        animRadius = handle.sourceRadius * (1.0 - ease);
        animOpacity = ease;
      }
    } else {
      // V9.0-M1 S3 物理惯性归位：承接下拉松手瞬间的二维速度矢量，在退场前段叠加极柔和弧线冲量，
      // 让图片如同随指尖自然抛回原网格卡位，彻底消除“松手停顿再归位”的割裂感。
      final double progress = (1.0 - ease).clamp(0.0, 1.0);
      final double inertiaBell = math.sin(progress * math.pi) * (1.0 - progress);
      final Offset rawVel = _frozenDepartureVelocity ?? Offset.zero;
      final Offset inertiaShift = Offset(
        (rawVel.dx * 0.042).clamp(-34.0, 34.0) * inertiaBell,
        (rawVel.dy * 0.048).clamp(-22.0, 44.0) * inertiaBell,
      );
      if (resolved != null) {
        final coveredSource = computeCoveredRectForSource(resolved, photoAspect);
        clipRect = Rect.lerp(resolved, fromRect, ease)!.shift(inertiaShift);
        imageRect = Rect.lerp(coveredSource, fromRect, ease)!.shift(inertiaShift);
        animRadius = handle.sourceRadius * (1.0 - ease);
        animOpacity = 1.0;
      } else {
        final Rect outRect = Rect.fromCenter(
          center: fromRect.center + Offset(inertiaShift.dx * 0.6, 26.0),
          width: fromRect.width * 0.84,
          height: fromRect.height * 0.84,
        );
        clipRect = Rect.lerp(outRect, fromRect, ease)!;
        imageRect = clipRect;
        animRadius = handle.sourceRadius * (1.0 - ease);
        animOpacity = ease;
      }
    }

    final photoTheme = _resolveCachedTheme(handle.activePhoto);
    final ImageProvider activeImg = handle.activePhoto.isAnimatedImage
        ? _resolveCachedStillFlightImage(
            handle.activePhoto,
            screenSize.width,
            media.devicePixelRatio,
          )
        : handle.activeProvider;
    final ImageProvider fallbackThumb = _resolveCachedFallbackThumb(
      handle.activePhoto,
      screenSize.width,
      media.devicePixelRatio,
    );

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // V9.0-M1 GPU 合成层精修：用 FadeTransition + RepaintBoundary 替代 Opacity，
        // 避免展开/退场每一帧对整棵看图页子树重建离屏 saveLayer。
        FadeTransition(
          opacity: AlwaysStoppedAnimation<double>(ease),
          child: RepaintBoundary(child: child),
        ),
        // 唯一的一张动态视口裁切飞行照片图层，确保零重影且零结尾比例跳变
        if (animOpacity > 0.005)
          Positioned.fromRect(
            rect: clipRect,
            child: IgnorePointer(
              child: FadeTransition(
                opacity: AlwaysStoppedAnimation<double>(animOpacity),
                child: RepaintBoundary(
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
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: <Widget>[
                          Positioned(
                            left: imageRect.left - clipRect.left,
                            top: imageRect.top - clipRect.top,
                            width: imageRect.width,
                            height: imageRect.height,
                            child: Image(
                              image: activeImg,
                              fit: BoxFit.fill,
                              gaplessPlayback: true,
                              frameBuilder: (context, imgChild, frame, wasSync) {
                                if (frame != null || wasSync) return imgChild;
                                return Image(
                                  image: fallbackThumb,
                                  fit: BoxFit.fill,
                                  gaplessPlayback: true,
                                );
                              },
                            ),
                          ),
                        ],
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

  static final RegExp _dimensionTagRegex = RegExp(r'^(\d+)\s*[×xX]\s*(\d+)');

  /// 解析照片真实宽高比：优先使用运行时解码实测值，其次解析数值比例或像素尺寸标签。
  static double resolvePhotoAspect(
    PhotoItem photo, {
    double? aspectOverride,
  }) {
    if (aspectOverride != null &&
        aspectOverride.isFinite &&
        aspectOverride > 0.1 &&
        aspectOverride < 10.0) {
      return aspectOverride;
    }
    final parsedHint = double.tryParse(photo.aspectHint);
    if (parsedHint != null && parsedHint > 0.1 && parsedHint < 10.0) {
      return parsedHint;
    }
    final match = _dimensionTagRegex.firstMatch(photo.exifTag.trim());
    if (match != null) {
      final w = int.tryParse(match.group(1)!);
      final h = int.tryParse(match.group(2)!);
      if (w != null && h != null && w > 0 && h > 0) {
        return (w / h).clamp(0.15, 6.0);
      }
    }
    if (photo.aspectHint == 'square') return 1.0;
    return photo.isLandscape ? 1.5 : 0.75;
  }

  /// 计算照片按 `BoxFit.cover` 填满源位卡片 [sourceRect] 时对应的实际图片绘制矩形。
  static Rect computeCoveredRectForSource(Rect sourceRect, double photoAspect) {
    final double safeAspect = photoAspect.clamp(0.15, 6.0);
    final double sourceAspect =
        sourceRect.width / math.max(1.0, sourceRect.height);
    final double w;
    final double h;
    if (safeAspect >= sourceAspect) {
      h = sourceRect.height;
      w = h * safeAspect;
    } else {
      w = sourceRect.width;
      h = w / safeAspect;
    }
    return Rect.fromCenter(
      center: sourceRect.center,
      width: w,
      height: h,
    );
  }

  /// 计算照片按 BoxFit.contain 在全屏中的标准显示矩形。
  static Rect computeContainedPhotoRect({
    required Size screenSize,
    required PhotoItem photo,
    double? aspectOverride,
  }) {
    final double ratio = resolvePhotoAspect(
      photo,
      aspectOverride: aspectOverride,
    );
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
