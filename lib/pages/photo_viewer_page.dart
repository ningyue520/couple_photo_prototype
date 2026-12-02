import 'dart:async';
import 'dart:math' as math;

import 'package:extended_image/extended_image.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/memory_interaction_store.dart';
import '../services/sound_service.dart';
import '../services/tilt_sensor_service.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/sparkle_burst_overlay.dart';
import '../widgets/spring_pressable.dart';

typedef TargetVisibilityChecker = bool Function(String photoId, {bool isCover});

/// 页面二：全屏看图页（破框展开 + 3D 翻转背面写悄悄话 + 心动微光光尘粒子）。
class PhotoViewerPage extends StatefulWidget {
  const PhotoViewerPage({
    super.key,
    required this.album,
    required this.store,
    required this.initialIndex,
    required this.openedFromCover,
    required this.thumbnailProviders,
    required this.isTargetVisible,
  });

  final AlbumModel album;
  final MemoryInteractionStore store;
  final int initialIndex;
  final bool openedFromCover;
  final Map<String, ImageProvider> thumbnailProviders;
  final TargetVisibilityChecker isTargetVisible;

  @override
  State<PhotoViewerPage> createState() => _PhotoViewerPageState();
}

class _PhotoViewerPageState extends State<PhotoViewerPage>
    with TickerProviderStateMixin {
  late final ExtendedPageController _pageController;
  final GlobalKey<ExtendedImageSlidePageState> _slidePageKey =
      GlobalKey<ExtendedImageSlidePageState>();

  late final AnimationController _doubleTapAnimationController;
  late final AnimationController _flipController;
  final SparkleBurstController _sparkleController = SparkleBurstController();
  final GlobalKey _heartButtonKey = GlobalKey();
  final TextEditingController _whisperController = TextEditingController();

  Animation<double>? _doubleTapAnimation;
  VoidCallback? _doubleTapListener;

  late int _currentIndex;
  bool _hasChangedPage = false;
  bool _showOverlay = true;
  bool _isSlidingDown = false;
  bool _isPopping = false;
  bool _heroEnabledForPop = true;
  bool _heroEnabledForSlide = true;
  bool _isFlipped = false;
  String _activeAuthor = '小满';

  final List<double> _doubleTapScales = <double>[1.0, 2.2];

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _pageController = ExtendedPageController(initialPage: widget.initialIndex);
    _doubleTapAnimationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );
    _flipController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    );
    TiltSensorService.instance.attach();
    _enterImmersiveMode();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _precacheNeighbors(_currentIndex);
      }
    });
  }

  @override
  void dispose() {
    TiltSensorService.instance.detach();
    _restoreSystemUi();
    _clearDoubleTapListener();
    _doubleTapAnimationController.dispose();
    _flipController.dispose();
    _sparkleController.dispose();
    _whisperController.dispose();
    _pageController.dispose();
    clearGestureDetailsCache();
    super.dispose();
  }

  void _enterImmersiveMode() {
    try {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } catch (_) {
      // 测试环境或部分平台忽略
    }
  }

  void _restoreSystemUi() {
    try {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } catch (_) {
      // 忽略异常
    }
  }

  void _clearDoubleTapListener() {
    if (_doubleTapListener != null) {
      _doubleTapAnimation?.removeListener(_doubleTapListener!);
      _doubleTapListener = null;
    }
  }

  void _precacheNeighbors(int index) {
    final media = MediaQuery.of(context);
    final photos = widget.album.photos;
    for (final offset in const <int>[-1, 1]) {
      final neighborIndex = index + offset;
      if (neighborIndex < 0 || neighborIndex >= photos.length) {
        continue;
      }
      final provider = PhotoImageProviders.fullScreen(
        photos[neighborIndex].assetPath,
        logicalScreenWidth: media.size.width,
        devicePixelRatio: media.devicePixelRatio,
      );
      unawaited(precacheImage(provider, context));
    }
  }

  bool _shouldUseHeroOnExit({required bool isSlideDismiss}) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return false;
    }
    final currentPhoto = widget.album.photos[_currentIndex];
    final bool returnToCover =
        !isSlideDismiss && widget.openedFromCover && !_hasChangedPage;
    return widget.isTargetVisible(
      currentPhoto.id,
      isCover: returnToCover,
    );
  }

  String _heroTagForPhoto(PhotoItem photo, {required bool isSlideDismiss}) {
    if (!isSlideDismiss &&
        widget.openedFromCover &&
        !_hasChangedPage &&
        photo.id == widget.album.coverPhoto.id) {
      return 'cover_${photo.id}';
    }
    return 'grid_${photo.id}';
  }

  void _handleDoubleTap(ExtendedImageGestureState state) {
    if (_isFlipped) {
      return;
    }
    final Offset? pointerDownPosition = state.pointerDownPosition;
    final double begin = state.gestureDetails?.totalScale ?? 1.0;
    final double end = (begin - _doubleTapScales[0]).abs() < 0.05
        ? _doubleTapScales[1]
        : _doubleTapScales[0];

    _clearDoubleTapListener();
    _doubleTapAnimationController.stop();
    _doubleTapAnimationController.reset();

    if (MediaQuery.disableAnimationsOf(context)) {
      state.handleDoubleTap(
        scale: end,
        doubleTapPosition: pointerDownPosition,
      );
      return;
    }

    _doubleTapAnimation = _doubleTapAnimationController.drive(
      Tween<double>(begin: begin, end: end).chain(
        CurveTween(curve: Curves.easeOutCubic),
      ),
    );
    _doubleTapListener = () {
      state.handleDoubleTap(
        scale: _doubleTapAnimation!.value,
        doubleTapPosition: pointerDownPosition,
      );
    };
    _doubleTapAnimation!.addListener(_doubleTapListener!);
    _doubleTapAnimationController.forward();
  }

  void _toggleFlip() {
    HapticFeedback.mediumImpact();
    SoundService.instance.playSfx(AppSoundEffect.shutter);
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _isFlipped = !_isFlipped;
      if (_isFlipped) {
        _showOverlay = true;
      }
    });
    if (MediaQuery.disableAnimationsOf(context)) {
      _flipController.value = _isFlipped ? 1.0 : 0.0;
    } else if (_isFlipped) {
      _flipController.forward();
    } else {
      _flipController.reverse();
    }
  }

  void _triggerHeartSparkle({Offset? origin}) {
    final currentPhoto = widget.album.photos[_currentIndex];
    HapticFeedback.lightImpact();
    SoundService.instance.playSfx(AppSoundEffect.sparkle);
    widget.store.addHeart(currentPhoto.id);

    Offset burstPoint = origin ?? MediaQuery.sizeOf(context).center(Offset.zero);
    if (origin == null) {
      final box =
          _heartButtonKey.currentContext?.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        burstPoint = box.localToGlobal(box.size.center(Offset.zero));
      }
    }
    _sparkleController.burstAt(burstPoint, count: 22);
  }

  void _submitWhisper() {
    final text = _whisperController.text.trim();
    if (text.isEmpty) {
      return;
    }
    final currentPhoto = widget.album.photos[_currentIndex];
    HapticFeedback.lightImpact();
    SoundService.instance.playSfx(AppSoundEffect.sparkle);
    widget.store.addWhisper(
      photoId: currentPhoto.id,
      author: _activeAuthor,
      text: text,
    );
    _whisperController.clear();
    FocusManager.instance.primaryFocus?.unfocus();
    final box = context.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize) {
      _sparkleController.burstAt(
        box.localToGlobal(Offset(box.size.width * 0.5, box.size.height * 0.65)),
        count: 16,
      );
    }
  }

  void _exitViewer() {
    if (_isFlipped) {
      _toggleFlip();
      return;
    }
    if (_isPopping) {
      return;
    }
    final useHero = _shouldUseHeroOnExit(isSlideDismiss: false);
    setState(() {
      _isPopping = true;
      _heroEnabledForPop = useHero;
    });
    _slidePageKey.currentState?.popPage();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        Navigator.of(context).pop();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final reduceMotion = media.disableAnimations;
    final currentPhoto = widget.album.photos[_currentIndex];
    final bool overlayVisible =
        (_showOverlay && !_isSlidingDown && !_isPopping) || _isFlipped;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          _exitViewer();
        }
      },
      child: ExtendedImageSlidePage(
        key: _slidePageKey,
        slideAxis: SlideAxis.vertical,
        slideType: SlideType.onlyImage,
        resetPageDuration: const Duration(milliseconds: 260),
        slidePageBackgroundHandler: (offset, pageSize) {
          final double dy = offset.dy <= 0 ? 0.0 : offset.dy;
          final double progress = (dy / (pageSize.height * 0.45)).clamp(0.0, 1.0);
          return AppTheme.viewerBg.withValues(alpha: 1.0 - progress * 0.85);
        },
        slideScaleHandler: (offset, {ExtendedImageSlidePageState? state}) {
          if (offset.dy <= 0) {
            return 1.0;
          }
          final height = MediaQuery.sizeOf(context).height;
          final ratio = (offset.dy / height).clamp(0.0, 0.5);
          return (1.0 - ratio * 0.35).clamp(0.72, 1.0);
        },
        slideOffsetHandler: (offset, {ExtendedImageSlidePageState? state}) {
          if (_isFlipped || offset.dy < 0) {
            return Offset(offset.dx, 0);
          }
          return offset;
        },
        slideEndHandler: (
          offset, {
          ExtendedImageSlidePageState? state,
          ScaleEndDetails? details,
        }) {
          if (_isFlipped) {
            return false;
          }
          final velocityY = details?.velocity.pixelsPerSecond.dy ?? 0.0;
          final shouldPop = offset.dy > 96 || (offset.dy > 42 && velocityY > 550);
          if (shouldPop) {
            final useHero = _shouldUseHeroOnExit(isSlideDismiss: true);
            if (mounted) {
              setState(() {
                _isPopping = true;
                _heroEnabledForPop = useHero;
              });
            }
          }
          return shouldPop;
        },
        onSlidingPage: (state) {
          final isSlidingDownNow = state.isSliding && state.offset.dy > 2.0;
          if (isSlidingDownNow != _isSlidingDown && mounted) {
            final canUseHero = isSlidingDownNow
                ? _shouldUseHeroOnExit(isSlideDismiss: true)
                : true;
            setState(() {
              _isSlidingDown = isSlidingDownNow;
              _heroEnabledForSlide = canUseHero;
            });
          }
        },
        child: Scaffold(
          backgroundColor: Colors.transparent,
          resizeToAvoidBottomInset: true,
          body: ListenableBuilder(
            listenable: widget.store,
            builder: (context, _) {
              final hearts = widget.store.heartCountFor(currentPhoto);
              final whispers = widget.store.whispersFor(currentPhoto);

              return Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  // 3D 空间翻转容器：正面是无损手势高清大图，背面是液态磨砂玻璃悄悄话相纸
                  AnimatedBuilder(
                    animation: _flipController,
                    builder: (context, _) {
                      final angle =
                          Curves.easeInOutCubic.transform(_flipController.value) *
                              math.pi;
                      final showBack = angle > math.pi * 0.5;
                      final matrix = Matrix4.identity()
                        ..setEntry(3, 2, 0.0011)
                        ..rotateY(angle);

                      return Transform(
                        transform: matrix,
                        alignment: Alignment.center,
                        child: showBack
                            ? Transform(
                                alignment: Alignment.center,
                                transform: Matrix4.rotationY(math.pi),
                                child: _PhotoBackPaperSide(
                                  photo: currentPhoto,
                                  whispers: whispers,
                                  activeAuthor: _activeAuthor,
                                  textController: _whisperController,
                                  onAuthorChanged: (author) {
                                    HapticFeedback.selectionClick();
                                    setState(() => _activeAuthor = author);
                                  },
                                  onSubmit: _submitWhisper,
                                  onFlipBack: _toggleFlip,
                                ),
                              )
                            : _buildFrontPhotoPageView(media, reduceMotion),
                      );
                    },
                  ),

                  // 顶部液态玻璃返回与章节标签栏
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      ignoring: !overlayVisible,
                      child: AnimatedOpacity(
                        opacity: overlayVisible ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 180),
                        child: Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: <Color>[
                                AppTheme.viewerBg.withValues(alpha: 0.72),
                                Colors.transparent,
                              ],
                            ),
                          ),
                          child: SafeArea(
                            bottom: false,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(12, 8, 16, 8),
                              child: Row(
                                children: <Widget>[
                                  Semantics(
                                    button: true,
                                    label: _isFlipped ? '翻回照片正面' : '返回影集页',
                                    child: IconButton(
                                      onPressed: _exitViewer,
                                      style: IconButton.styleFrom(
                                        minimumSize: const Size(
                                          AppTheme.minTapTarget,
                                          AppTheme.minTapTarget,
                                        ),
                                        foregroundColor: AppTheme.viewerFg,
                                      ),
                                      icon: const Icon(
                                        Icons.arrow_back_ios_new_rounded,
                                        size: 20,
                                      ),
                                      tooltip: '返回',
                                    ),
                                  ),
                                  const Spacer(),
                                  LiquidGlassContainer(
                                    borderRadius: 999,
                                    isDark: true,
                                    blurSigma: 12,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    child: Text(
                                      '${_currentIndex + 1} / ${widget.album.photos.length}',
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        letterSpacing: 1.0,
                                        color: AppTheme.viewerFg,
                                      ),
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

                  // 底部字幕 + 液态玻璃互动岛（正面显示，翻转背面时隐藏以免遮挡输入框）
                  if (!_isFlipped)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: IgnorePointer(
                        ignoring: !overlayVisible,
                        child: AnimatedOpacity(
                          opacity: overlayVisible ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 180),
                          child: Container(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.bottomCenter,
                                end: Alignment.topCenter,
                                colors: <Color>[
                                  AppTheme.viewerBg.withValues(alpha: 0.88),
                                  AppTheme.viewerBg.withValues(alpha: 0.36),
                                  Colors.transparent,
                                ],
                              ),
                            ),
                            child: SafeArea(
                              top: false,
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  18,
                                  24,
                                  18,
                                  14,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      '${currentPhoto.timeLabel} · ${currentPhoto.caption}',
                                      style: AppTheme.captionLightStyle.copyWith(
                                        fontSize: 14.5,
                                        letterSpacing: 0.3,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '${currentPhoto.location} · ${currentPhoto.weatherTag}',
                                      style: AppTheme.secondaryMetaStyle.copyWith(
                                        fontSize: 12,
                                        color: AppTheme.viewerFgMuted,
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    ValueListenableBuilder<Offset>(
                                      valueListenable:
                                          TiltSensorService.instance.tilt,
                                      builder: (context, tilt, _) {
                                        return LiquidGlassContainer(
                                          borderRadius: 999,
                                          isDark: true,
                                          blurSigma: 16,
                                          tilt: tilt,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 5,
                                          ),
                                          child: Row(
                                            children: <Widget>[
                                              Expanded(
                                                child: Semantics(
                                                  button: true,
                                                  label: '翻转照片背面查看和写悄悄话',
                                                  child: SpringPressable(
                                                    onTap: _toggleFlip,
                                                    borderRadius: 999,
                                                    rippleColor:
                                                        AppTheme.accentRoseSoft,
                                                    child: SizedBox(
                                                      height: 42,
                                                      child: Row(
                                                        mainAxisAlignment:
                                                            MainAxisAlignment
                                                                .center,
                                                        children: <Widget>[
                                                          const Icon(
                                                            Icons
                                                                .flip_camera_android_rounded,
                                                            size: 17,
                                                            color:
                                                                AppTheme.viewerFg,
                                                          ),
                                                          const SizedBox(
                                                              width: 6),
                                                          Text(
                                                            '翻面悄悄话 (${whispers.length})',
                                                            style:
                                                                const TextStyle(
                                                              fontSize: 13.5,
                                                              color: AppTheme
                                                                  .viewerFg,
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              Container(
                                                width: 1,
                                                height: 22,
                                                color: Colors.white
                                                    .withValues(alpha: 0.16),
                                              ),
                                              Expanded(
                                                child: Semantics(
                                                  button: true,
                                                  label:
                                                      '点亮心动微光，当前 $hearts 次',
                                                  child: SpringPressable(
                                                    key: _heartButtonKey,
                                                    onTap: () =>
                                                        _triggerHeartSparkle(),
                                                    borderRadius: 999,
                                                    rippleColor:
                                                        AppTheme.accentGold,
                                                    child: SizedBox(
                                                      height: 42,
                                                      child: Row(
                                                        mainAxisAlignment:
                                                            MainAxisAlignment
                                                                .center,
                                                        children: <Widget>[
                                                          const Icon(
                                                            Icons.auto_awesome,
                                                            size: 17,
                                                            color: AppTheme
                                                                .accentGold,
                                                          ),
                                                          const SizedBox(
                                                              width: 6),
                                                          Text(
                                                            '心动微光 · $hearts',
                                                            style:
                                                                const TextStyle(
                                                              fontSize: 13.5,
                                                              color: AppTheme
                                                                  .viewerFg,
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        );
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                  // 顶层暖金玫瑰微光粒子画布
                  Positioned.fill(
                    child: SparkleBurstOverlay(controller: _sparkleController),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildFrontPhotoPageView(MediaQueryData media, bool reduceMotion) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () {
        setState(() {
          _showOverlay = !_showOverlay;
        });
      },
      onLongPressStart: (details) {
        _triggerHeartSparkle(origin: details.globalPosition);
      },
      child: ExtendedImageGesturePageView.builder(
        controller: _pageController,
        itemCount: widget.album.photos.length,
        scrollDirection: Axis.horizontal,
        onPageChanged: (index) {
          setState(() {
            _currentIndex = index;
            _hasChangedPage = index != widget.initialIndex || _hasChangedPage;
          });
          _precacheNeighbors(index);
        },
        itemBuilder: (context, index) {
          final photo = widget.album.photos[index];
          final fullProvider = PhotoImageProviders.fullScreen(
            photo.assetPath,
            logicalScreenWidth: media.size.width,
            devicePixelRatio: media.devicePixelRatio,
          );
          final thumbProvider = widget.thumbnailProviders[photo.id];

          return ExtendedImage(
            image: fullProvider,
            fit: BoxFit.contain,
            mode: ExtendedImageMode.gesture,
            enableSlideOutPage: true,
            gaplessPlayback: true,
            clearMemoryCacheWhenDispose: false,
            filterQuality: FilterQuality.medium,
            semanticLabel: '${photo.timeLabel}，${photo.caption}',
            initGestureConfigHandler: (state) {
              return GestureConfig(
                minScale: 1.0,
                maxScale: 3.0,
                initialScale: 1.0,
                speed: 1.0,
                inertialSpeed: 100.0,
                inPageView: true,
                initialAlignment: InitialAlignment.center,
              );
            },
            onDoubleTap: _handleDoubleTap,
            heroBuilderForSlidingPage: (child) {
              if (reduceMotion ||
                  (_isPopping && !_heroEnabledForPop) ||
                  (_isSlidingDown && !_heroEnabledForSlide)) {
                return child;
              }
              final tag = _heroTagForPhoto(
                photo,
                isSlideDismiss: _isSlidingDown,
              );
              return Hero(
                tag: tag,
                flightShuttleBuilder: (
                  flightContext,
                  animation,
                  flightDirection,
                  fromHeroContext,
                  toHeroContext,
                ) {
                  return Material(
                    color: Colors.transparent,
                    child: toHeroContext.widget,
                  );
                },
                child: child,
              );
            },
            loadStateChanged: (state) {
              switch (state.extendedImageLoadState) {
                case LoadState.loading:
                  if (thumbProvider != null) {
                    return Image(
                      image: thumbProvider,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                      excludeFromSemantics: true,
                    );
                  }
                  return const Center(
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppTheme.viewerFgMuted,
                      ),
                    ),
                  );
                case LoadState.completed:
                  return null;
                case LoadState.failed:
                  return const Center(
                    child: Text(
                      '照片暂时无法显示',
                      style: AppTheme.captionLightStyle,
                    ),
                  );
              }
            },
          );
        },
      ),
    );
  }
}

/// 3D 翻转背面：液态磨砂玻璃相纸 + 印章 + 双人悄悄话留言本。
class _PhotoBackPaperSide extends StatelessWidget {
  const _PhotoBackPaperSide({
    required this.photo,
    required this.whispers,
    required this.activeAuthor,
    required this.textController,
    required this.onAuthorChanged,
    required this.onSubmit,
    required this.onFlipBack,
  });

  final PhotoItem photo;
  final List<WhisperNote> whispers;
  final String activeAuthor;
  final TextEditingController textController;
  final ValueChanged<String> onAuthorChanged;
  final VoidCallback onSubmit;
  final VoidCallback onFlipBack;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppTheme.viewerBg.withValues(alpha: 0.92),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 62, 20, 18),
          child: LiquidGlassContainer(
            borderRadius: 26,
            isDark: true,
            blurSigma: 20,
            fillColor: const Color(0xCC231C22),
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: <Widget>[
                    Flexible(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: AppTheme.accentGold.withValues(alpha: 0.55),
                          ),
                        ),
                        child: Text(
                          '${photo.timeLabel} · ${photo.weatherTag}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppTheme.accentGold,
                            letterSpacing: 0.6,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Semantics(
                      button: true,
                      label: '翻回照片正面',
                      child: TextButton.icon(
                        onPressed: onFlipBack,
                        style: TextButton.styleFrom(
                          foregroundColor: AppTheme.viewerFg,
                          minimumSize: const Size(48, 40),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        icon: const Icon(Icons.flip_to_front_rounded, size: 17),
                        label: const Text('翻回正面', style: TextStyle(fontSize: 13)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  photo.location,
                  style: AppTheme.albumTitleStyle.copyWith(
                    color: AppTheme.viewerFg,
                    fontSize: 21,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '「${photo.caption}」',
                  style: AppTheme.captionLightStyle.copyWith(
                    color: AppTheme.viewerFgMuted,
                  ),
                ),
                const SizedBox(height: 14),
                Container(
                  height: 0.8,
                  color: Colors.white.withValues(alpha: 0.14),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: ListView.separated(
                    itemCount: whispers.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, index) {
                      final note = whispers[index];
                      final isRight = note.author == '阿泽';
                      return Align(
                        alignment: isRight
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 270),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 13,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: isRight
                                  ? AppTheme.accentRose.withValues(alpha: 0.34)
                                  : Colors.white.withValues(alpha: 0.10),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: isRight
                                    ? AppTheme.accentRoseSoft.withValues(
                                        alpha: 0.32,
                                      )
                                    : Colors.white.withValues(alpha: 0.14),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      note.author,
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: AppTheme.accentGold,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      note.timeLabel,
                                      style: const TextStyle(
                                        fontSize: 10.5,
                                        color: AppTheme.viewerFgMuted,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  note.text,
                                  style: AppTheme.captionLightStyle.copyWith(
                                    fontSize: 13.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: <Widget>[
                    _AuthorChip(
                      label: '小满',
                      selected: activeAuthor == '小满',
                      onTap: () => onAuthorChanged('小满'),
                    ),
                    const SizedBox(width: 6),
                    _AuthorChip(
                      label: '阿泽',
                      selected: activeAuthor == '阿泽',
                      onTap: () => onAuthorChanged('阿泽'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: TextField(
                        controller: textController,
                        style: const TextStyle(
                          fontSize: 14,
                          color: AppTheme.viewerFg,
                        ),
                        decoration: InputDecoration(
                          hintText: '写一句此刻想对 TA 说的话…',
                          hintStyle: TextStyle(
                            fontSize: 13.5,
                            color: AppTheme.viewerFgMuted.withValues(alpha: 0.75),
                          ),
                          filled: true,
                          fillColor: Colors.white.withValues(alpha: 0.08),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 11,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(999),
                            borderSide: BorderSide(
                              color: Colors.white.withValues(alpha: 0.16),
                            ),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(999),
                            borderSide: BorderSide(
                              color: Colors.white.withValues(alpha: 0.16),
                            ),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(999),
                            borderSide: const BorderSide(
                              color: AppTheme.accentGold,
                            ),
                          ),
                        ),
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => onSubmit(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Semantics(
                      button: true,
                      label: '发送悄悄话',
                      child: FilledButton(
                        onPressed: onSubmit,
                        style: FilledButton.styleFrom(
                          backgroundColor: AppTheme.accentRose,
                          foregroundColor: AppTheme.onAccent,
                          minimumSize: const Size(64, 46),
                          shape: const StadiumBorder(),
                          elevation: 0,
                        ),
                        child: const Text('记下'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AuthorChip extends StatelessWidget {
  const _AuthorChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? AppTheme.accentRose
              : Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected
                ? AppTheme.accentRoseSoft.withValues(alpha: 0.6)
                : Colors.white.withValues(alpha: 0.16),
          ),
        ),
        child: Text(
          '以 $label 写',
          style: TextStyle(
            fontSize: 12,
            color: selected ? AppTheme.onAccent : AppTheme.viewerFgMuted,
          ),
        ),
      ),
    );
  }
}
