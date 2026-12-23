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
  }) : activePhoto = initialPhoto,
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

  /// 当前看图器实际生效的舞台内边距（平板旋转或开关对开 EXIF 侧栏时动态更新，
  /// 彻底避免退场飞行仍沿用入场时固化的 `targetStageInsets` 导致起点错位瞬移）。
  EdgeInsets? activeStageInsets;
}

/// 单图层源位动态视口裁切展开/归位看图路由（V11.2 120Hz 零 Reparenting 引擎）：
/// 1) 始终保持固定 `Stack([Positioned.fill(FadeTransition(child)), if (isAnimating) FlyingOverlay])` 拓扑，
///    彻底消灭入场 `completed` 与退场首帧整棵 `PhotoViewerPage` Reparenting 重挂载；
/// 2) 飞行层移除内部 `RepaintBoundary` 与每帧变化的 `blurRadius`，改用纯 GPU 仿射 `Transform`
///    平移缩放 + 静态阴影透明度过渡，每帧零子树 re-layout；
/// 3) 入场/退场首帧各快照一次源位矩形；在 `addStatusListener` 中原子同步隐藏标志零 1 帧延迟；
/// 4) 支持可选 [targetStageInsets]，供平板横屏对开场景精确飞向左侧舞台不偏心跳变。
class PhotoZoomRoute extends PageRoute<void> {
  PhotoZoomRoute({
    required this.handle,
    required this.resolveSourceRect,
    required this.hiddenPhotoIdNotifier,
    required this.pageBuilder,
    this.targetStageInsets = EdgeInsets.zero,
    this.resolveStageInsets,
  });

  final PhotoZoomHandle handle;
  final PhotoRectResolver resolveSourceRect;
  final ValueNotifier<String?> hiddenPhotoIdNotifier;
  final Widget Function(
    BuildContext context,
    Animation<double> animation,
    ValueNotifier<bool> hideViewerPhotoNotifier,
  ) pageBuilder;
  final EdgeInsets targetStageInsets;
  final EdgeInsets Function(Size screenSize)? resolveStageInsets;

  final ValueNotifier<bool> _hideViewerPhoto = ValueNotifier<bool>(true);
  bool _disposed = false;

  Animation<double>? _attachedAnimation;
  CurvedAnimation? _bgFadeCurved;

  // 入场/退场本轮命中即缓存源位矩形（窗口尺寸或激活照片变化、或 didPop 时自动失效）
  Size? _snapshotScreenSize;
  String? _forwardSnapshotPhotoId;
  Rect? _forwardSourceSnapshot;
  String? _reverseSnapshotPhotoId;
  Rect? _reverseSourceSnapshot;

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
  Duration get transitionDuration =>
      _isReduceMotion ? AppMotion.reducedMotionFade : AppMotion.zoomForward;

  @override
  Duration get reverseTransitionDuration =>
      _isReduceMotion ? AppMotion.reducedMotionFade : AppMotion.zoomReverse;

  bool get _isReduceMotion {
    if (WidgetsBinding
        .instance
        .platformDispatcher
        .accessibilityFeatures
        .disableAnimations) {
      return true;
    }
    final nav = navigator;
    if (nav == null || !nav.mounted) return false;
    return AppMotion.reduceMotionOf(nav.context);
  }

  void _setHiddenPhotoSafe(String? photoId) {
    try {
      if (hiddenPhotoIdNotifier.value != photoId) {
        hiddenPhotoIdNotifier.value = photoId;
      }
    } catch (_) {
      // 父组件提前销毁 notifier 时安全忽略。
    }
  }

  void _clearHiddenPhotoIfOwned() {
    try {
      final currentHidden = hiddenPhotoIdNotifier.value;
      if (currentHidden != null &&
          (currentHidden == handle.activePhoto.id ||
              currentHidden == handle.initialPhoto.id ||
              handle.touchedPhotoIds.contains(currentHidden))) {
        hiddenPhotoIdNotifier.value = null;
      }
    } catch (_) {
      // 父组件提前销毁 notifier 时安全忽略。
    }
  }

  void _resetSnapshots() {
    _snapshotScreenSize = null;
    _forwardSnapshotPhotoId = null;
    _forwardSourceSnapshot = null;
    _reverseSnapshotPhotoId = null;
    _reverseSourceSnapshot = null;
  }

  void _attachAnimationIfNeeded(Animation<double> animation) {
    if (identical(_attachedAnimation, animation)) {
      return;
    }
    _attachedAnimation?.removeStatusListener(_handleAnimationStatus);
    _bgFadeCurved?.dispose();
    _attachedAnimation = animation;
    _bgFadeCurved = CurvedAnimation(
      parent: animation,
      curve: AppMotion.switchCurve,
      reverseCurve: AppMotion.switchCurve,
    );
    animation.addStatusListener(_handleAnimationStatus);
  }

  void _handleAnimationStatus(AnimationStatus status) {
    if (_disposed) return;
    if (_isReduceMotion) {
      if (_hideViewerPhoto.value) {
        _hideViewerPhoto.value = false;
      }
      _clearHiddenPhotoIfOwned();
      return;
    }
    switch (status) {
      case AnimationStatus.forward:
      case AnimationStatus.reverse:
        handle.touchedPhotoIds.add(handle.activePhoto.id);
        if (!_hideViewerPhoto.value) {
          _hideViewerPhoto.value = true;
        }
        _setHiddenPhotoSafe(handle.activePhoto.id);
      case AnimationStatus.completed:
        if (_hideViewerPhoto.value) {
          _hideViewerPhoto.value = false;
        }
        _clearHiddenPhotoIfOwned();
      case AnimationStatus.dismissed:
        if (_hideViewerPhoto.value) {
          _hideViewerPhoto.value = false;
        }
        _clearHiddenPhotoIfOwned();
        _frozenDepartureRect = null;
        _frozenDepartureVelocity = null;
        _resetSnapshots();
    }
  }

  @override
  TickerFuture didPush() {
    _forwardSourceSnapshot = null;
    _forwardSnapshotPhotoId = null;
    if (!_disposed) {
      if (_isReduceMotion) {
        _setHiddenPhotoSafe(null);
        _hideViewerPhoto.value = false;
      } else {
        handle.touchedPhotoIds.add(handle.activePhoto.id);
        _setHiddenPhotoSafe(handle.activePhoto.id);
        _hideViewerPhoto.value = true;
      }
    }
    return super.didPush();
  }

  @override
  bool didPop(void result) {
    _frozenDepartureRect = handle.departureVisualRect;
    _frozenDepartureVelocity = handle.departureVelocity;
    // 清理旧源位缓存，确保跨图翻页退场只认当前停留照片的真实坐标，绝不误飞回旧卡。
    _reverseSourceSnapshot = null;
    _reverseSnapshotPhotoId = null;
    if (!_disposed) {
      if (_isReduceMotion) {
        _setHiddenPhotoSafe(null);
        _hideViewerPhoto.value = false;
      } else {
        handle.touchedPhotoIds.add(handle.activePhoto.id);
        _setHiddenPhotoSafe(handle.activePhoto.id);
        _hideViewerPhoto.value = true;
      }
    }
    return super.didPop(result);
  }

  @override
  void dispose() {
    _disposed = true;
    _attachedAnimation?.removeStatusListener(_handleAnimationStatus);
    _attachedAnimation = null;
    _bgFadeCurved?.dispose();
    _bgFadeCurved = null;
    _clearHiddenPhotoIfOwned();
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
        '${photo.id}::${photo.assetPath}::${photo.sha256 ?? ''}::${photo.isAnimatedImage}::${screenWidth.round()}::$dpr';
    if (_cachedThumbKey == key && _cachedFallbackThumb != null) {
      return _cachedFallbackThumb!;
    }
    final provider = PhotoImageProviders.stillForTier(
      photo.assetPath,
      tier: PhotoDecodeTier.editorialCard,
      logicalScreenWidth: screenWidth,
      devicePixelRatio: dpr,
      isAnimated: photo.isAnimatedImage,
      sha256: photo.sha256,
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
    final key =
        '${photo.id}::${photo.assetPath}::${photo.sha256 ?? ''}::${screenWidth.round()}::$dpr';
    if (_cachedStillFlightKey == key && _cachedStillFlightProvider != null) {
      return _cachedStillFlightProvider!;
    }
    final provider = PhotoImageProviders.stillForTier(
      photo.assetPath,
      tier: PhotoDecodeTier.viewerFit,
      logicalScreenWidth: screenWidth,
      devicePixelRatio: dpr,
      isAnimated: true,
      sha256: photo.sha256,
    );
    _cachedStillFlightKey = key;
    _cachedStillFlightProvider = provider;
    return provider;
  }

  Rect? _resolveSnapshotSourceRect({
    required bool isReversing,
    required Size screenSize,
    required String photoId,
  }) {
    if (_snapshotScreenSize != screenSize) {
      _resetSnapshots();
      _snapshotScreenSize = screenSize;
    }
    if (!isReversing) {
      if (_forwardSourceSnapshot != null &&
          _forwardSnapshotPhotoId == photoId) {
        return _forwardSourceSnapshot;
      }
      final resolved = resolveSourceRect(photoId);
      if (resolved != null) {
        _forwardSnapshotPhotoId = photoId;
        _forwardSourceSnapshot = resolved;
      }
      return resolved;
    }
    if (_reverseSourceSnapshot != null && _reverseSnapshotPhotoId == photoId) {
      return _reverseSourceSnapshot;
    }
    final resolved = resolveSourceRect(photoId);
    if (resolved != null) {
      _reverseSnapshotPhotoId = photoId;
      _reverseSourceSnapshot = resolved;
    }
    return resolved;
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    _attachAnimationIfNeeded(animation);
    return pageBuilder(context, animation, _hideViewerPhoto);
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    _attachAnimationIfNeeded(animation);
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Animation<double> bgFade =
        reduceMotion ? animation : (_bgFadeCurved ?? animation);
    final bool isAnimating =
        !reduceMotion && animation.status != AnimationStatus.completed;

    Widget? flyingOverlay;
    if (isAnimating) {
      final Size screenSize = MediaQuery.sizeOf(context);
      final double dpr = MediaQuery.devicePixelRatioOf(context);
      flyingOverlay = _buildFlyingOverlay(
        animation: animation,
        screenSize: screenSize,
        dpr: dpr,
      );
    }

    // 恒定单拓扑：任何状态（forward / completed / reverse / reduceMotion）均保持
    // Stack -> Positioned.fill -> FadeTransition -> child，零 Reparenting 重挂载。
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Positioned.fill(
          child: FadeTransition(
            opacity: bgFade,
            child: child,
          ),
        ),
        ?flyingOverlay,
      ],
    );
  }

  Widget? _buildFlyingOverlay({
    required Animation<double> animation,
    required Size screenSize,
    required double dpr,
  }) {
    final bool isReversing =
        animation.status == AnimationStatus.reverse ||
        animation.status == AnimationStatus.dismissed;
    final double rawT = animation.value.clamp(0.0, 1.0);
    final double ease = AppMotion.switchCurve.transform(rawT);

    final Rect? snapshotSourceRect = _resolveSnapshotSourceRect(
      isReversing: isReversing,
      screenSize: screenSize,
      photoId: handle.activePhoto.id,
    );
    final double photoAspect = resolvePhotoAspect(
      handle.activePhoto,
      aspectOverride: handle.activeAspectRatio,
    );

    final EdgeInsets effectiveStageInsets =
        handle.activeStageInsets ??
        resolveStageInsets?.call(screenSize) ??
        targetStageInsets;
    final Rect screenTargetRect = computeContainedPhotoRect(
      screenSize: screenSize,
      photo: handle.activePhoto,
      aspectOverride: photoAspect,
      stageInsets: effectiveStageInsets,
    );

    final Rect fallbackCenterRect =
        snapshotSourceRect ??
        Rect.fromCenter(
          center: screenTargetRect.center,
          width: screenTargetRect.width * 0.84,
          height: screenTargetRect.height * 0.84,
        );

    final Rect fromRect = isReversing
        ? (_frozenDepartureRect ?? screenTargetRect)
        : screenTargetRect;

    final Rect clipRect;
    final Rect imageRect;
    final double animOpacity;
    final double animRadius = ease > 0.92
        ? 0.0
        : handle.sourceRadius * (1.0 - ease);

    if (!isReversing) {
      if (snapshotSourceRect != null) {
        final coveredSource = computeCoveredRectForSource(
          snapshotSourceRect,
          photoAspect,
        );
        clipRect = Rect.lerp(snapshotSourceRect, screenTargetRect, ease)!;
        imageRect = Rect.lerp(coveredSource, screenTargetRect, ease)!;
        animOpacity = 1.0;
      } else {
        clipRect = Rect.lerp(fallbackCenterRect, screenTargetRect, ease)!;
        imageRect = clipRect;
        animOpacity = ease;
      }
    } else {
      // 物理惯性归位：承接下拉松手瞬间的二维速度矢量，在退场前段叠加极柔和弧线冲量。
      final double progress = (1.0 - ease).clamp(0.0, 1.0);
      final double inertiaBell =
          math.sin(progress * math.pi) * (1.0 - progress);
      final Offset rawVel = _frozenDepartureVelocity ?? Offset.zero;
      final Offset inertiaShift = Offset(
        (rawVel.dx * 0.042).clamp(-34.0, 34.0) * inertiaBell,
        (rawVel.dy * 0.048).clamp(-22.0, 44.0) * inertiaBell,
      );
      if (snapshotSourceRect != null) {
        final coveredSource = computeCoveredRectForSource(
          snapshotSourceRect,
          photoAspect,
        );
        clipRect = Rect.lerp(
          snapshotSourceRect,
          fromRect,
          ease,
        )!.shift(inertiaShift);
        imageRect = Rect.lerp(
          coveredSource,
          fromRect,
          ease,
        )!.shift(inertiaShift);
        animOpacity = 1.0;
      } else {
        final double horizontalDrift = (rawVel.dx * 0.028).clamp(-28.0, 28.0);
        final double verticalDrift = rawVel.dy.abs() > 80.0
            ? (rawVel.dy * 0.036).clamp(-36.0, 42.0)
            : 26.0;
        final Rect outRect = Rect.fromCenter(
          center: fromRect.center + Offset(horizontalDrift, verticalDrift),
          width: fromRect.width * 0.84,
          height: fromRect.height * 0.84,
        );
        clipRect = Rect.lerp(outRect, fromRect, ease)!.shift(
          Offset(inertiaShift.dx * 0.4, inertiaShift.dy * 0.4),
        );
        imageRect = clipRect;
        animOpacity = ease;
      }
    }

    if (animOpacity <= 0.005) {
      return null;
    }

    final photoTheme = _resolveCachedTheme(handle.activePhoto);
    final ImageProvider activeImg = handle.activePhoto.isAnimatedImage
        ? _resolveCachedStillFlightImage(
            handle.activePhoto,
            screenSize.width,
            dpr,
          )
        : handle.activeProvider;
    // Photo IDs can be reused in other albums or survive media replacement.
    final active = handle.activePhoto;
    final initial = handle.initialPhoto;
    final sameMedia = active.id == initial.id &&
        active.assetPath == initial.assetPath &&
        active.sha256 == initial.sha256 &&
        active.isAnimatedImage == initial.isAnimatedImage;
    final ImageProvider fallbackThumb = sameMedia
        ? handle.initialProvider
        : _resolveCachedFallbackThumb(active, screenSize.width, dpr);

    // 基准尺寸全程恒定，图像与阴影全部通过纯 GPU 仿射矩阵变换映射，零每帧子布局重排。
    final double baseW = math.max(1.0, screenTargetRect.width);
    final double baseH = math.max(1.0, screenTargetRect.height);
    final Matrix4 imageMatrix = _rectAffineMatrix(
      baseWidth: baseW,
      baseHeight: baseH,
      targetRect: imageRect,
    );
    final double shadowOpacity = ((1.0 - ease) * animOpacity).clamp(0.0, 1.0);
    final Color glowColor = photoTheme.photoAmbientGlowColor;

    return Positioned.fill(
      child: IgnorePointer(
        child: FadeTransition(
          opacity: AlwaysStoppedAnimation<double>(animOpacity),
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              // 静态预烘焙阴影（恒定 blurRadius=18 永久命中 GPU 阴影缓存，仅动画 opacity）
              if (shadowOpacity > 0.01 && glowColor.a > 0.0)
                Align(
                  alignment: Alignment.topLeft,
                  child: FadeTransition(
                    opacity: AlwaysStoppedAnimation<double>(shadowOpacity),
                    child: Transform(
                      alignment: Alignment.topLeft,
                      transform: _rectAffineMatrix(
                        baseWidth: baseW,
                        baseHeight: baseH,
                        targetRect: clipRect,
                      ),
                      child: SizedBox(
                        width: baseW,
                        height: baseH,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(
                              handle.sourceRadius,
                            ),
                            boxShadow: <BoxShadow>[
                              BoxShadow(
                                color: glowColor,
                                blurRadius: 18.0,
                                offset: const Offset(0, 8),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              // 唯一的一张动态视口裁切飞行照片图层（无内部 RepaintBoundary、纯 GPU Transform）
              ClipRRect(
                clipper: _FlightRRectClipper(
                  rect: clipRect,
                  radius: animRadius,
                ),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Transform(
                    alignment: Alignment.topLeft,
                    transform: imageMatrix,
                    child: SizedBox(
                      width: baseW,
                      height: baseH,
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
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static Matrix4 _rectAffineMatrix({
    required double baseWidth,
    required double baseHeight,
    required Rect targetRect,
  }) {
    final double sx = math.max(0.001, targetRect.width / baseWidth);
    final double sy = math.max(0.001, targetRect.height / baseHeight);
    return Matrix4.identity()
      ..setEntry(0, 3, targetRect.left)
      ..setEntry(1, 3, targetRect.top)
      ..setEntry(0, 0, sx)
      ..setEntry(1, 1, sy);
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

  /// 计算照片按 `BoxFit.contain` 在目标舞台区（扣除可选 [stageInsets]）中的标准显示矩形。
  static Rect computeContainedPhotoRect({
    required Size screenSize,
    required PhotoItem photo,
    double? aspectOverride,
    EdgeInsets stageInsets = EdgeInsets.zero,
  }) {
    final double ratio = resolvePhotoAspect(
      photo,
      aspectOverride: aspectOverride,
    );
    final double stageW = math.max(1.0, screenSize.width - stageInsets.horizontal);
    final double stageH = math.max(1.0, screenSize.height - stageInsets.vertical);
    final double stageRatio = stageW / stageH;
    final double w;
    final double h;
    if (ratio >= stageRatio) {
      w = stageW;
      h = w / math.max(0.2, ratio);
    } else {
      h = stageH;
      w = h * ratio;
    }
    return Rect.fromCenter(
      center: Offset(
        stageInsets.left + stageW * 0.5,
        stageInsets.top + stageH * 0.5,
      ),
      width: w,
      height: h,
    );
  }
}

class _FlightRRectClipper extends CustomClipper<RRect> {
  const _FlightRRectClipper({
    required this.rect,
    required this.radius,
  });

  final Rect rect;
  final double radius;

  @override
  RRect getClip(Size size) {
    return RRect.fromRectAndRadius(rect, Radius.circular(radius));
  }

  @override
  bool shouldReclip(covariant _FlightRRectClipper oldClipper) {
    return oldClipper.rect != rect || oldClipper.radius != radius;
  }
}
