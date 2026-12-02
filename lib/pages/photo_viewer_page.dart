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
import '../widgets/silk_shader_canvas.dart';
import '../widgets/sparkle_burst_overlay.dart';
import '../widgets/spring_pressable.dart';

typedef TargetVisibilityChecker = bool Function(String photoId, {bool isCover});

/// 页面二：全屏看图页（V3 极简正面 × 0.6x 视差窗帘切页 × 跟手 3D 掀卡翻面 × 仙女棒星轨）。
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
  final Map<int, GlobalKey<ExtendedImageGestureState>> _gestureKeys =
      <int, GlobalKey<ExtendedImageGestureState>>{};

  late final AnimationController _doubleTapAnimationController;
  late final AnimationController _flipController;
  late final AnimationController _peekController;
  final SparkleBurstController _sparkleController = SparkleBurstController();
  final GlobalKey _heartButtonKey = GlobalKey();
  final TextEditingController _whisperController = TextEditingController();

  Animation<double>? _doubleTapAnimation;
  VoidCallback? _doubleTapListener;
  Timer? _flipPeekTimer;

  late int _currentIndex;
  bool _hasChangedPage = false;
  bool _showOverlay = true;
  bool _isSlidingDown = false;
  double _slideProgress = 0.0;
  bool _isPopping = false;
  bool _heroEnabledForPop = true;
  bool _heroEnabledForSlide = true;
  bool _isFlipped = false;
  String _activeAuthor = '小满';

  // 跟手 3D 掀卡翻面指针状态
  int _activePointers = 0;
  int? _trackingPointer;
  Offset? _pointerStartPos;
  Offset? _lastPointerPos;
  int _lastPointerTimeMs = 0;
  double _pointerVelocityY = 0.0;
  bool _isDraggingFlipUp = false;
  bool _magneticSnapFired = false;

  // 仙女棒星轨节流记数状态
  Offset? _lastWandHeartPos;
  int _lastWandHeartMs = 0;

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
    _peekController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    );
    TiltSensorService.instance.attach();
    _enterImmersiveMode();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      _precacheNeighbors(_currentIndex);
      _scheduleFlipPeekIfNeeded();
    });
  }

  @override
  void dispose() {
    _flipPeekTimer?.cancel();
    TiltSensorService.instance.detach();
    _restoreSystemUi();
    _clearDoubleTapListener();
    _doubleTapAnimationController.dispose();
    _flipController.dispose();
    _peekController.dispose();
    _sparkleController.dispose();
    _whisperController.dispose();
    _pageController.dispose();
    clearGestureDetailsCache();
    super.dispose();
  }

  void _scheduleFlipPeekIfNeeded() {
    if (widget.store.hasDiscoveredFlip ||
        MediaQuery.disableAnimationsOf(context)) {
      return;
    }
    _flipPeekTimer = Timer(const Duration(milliseconds: 900), () async {
      if (!mounted ||
          _isFlipped ||
          _isPopping ||
          _isDraggingFlipUp ||
          widget.store.hasDiscoveredFlip) {
        return;
      }
      try {
        await _peekController.forward();
        if (mounted) {
          await _peekController.reverse();
        }
      } catch (_) {
        // 忽略中断
      }
    });
  }

  void _enterImmersiveMode() {
    try {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } catch (_) {
      // 测试或平台不支持时忽略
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

  double _currentImageScale() {
    final state = _gestureKeys[_currentIndex]?.currentState;
    return state?.gestureDetails?.totalScale ?? 1.0;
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

  void _snapFlipTo(bool flipToBack) {
    if (flipToBack) {
      widget.store.markFlipDiscovered();
    }
    V3HapticsBridge.trigger(flipToBack ? 'magnetic_snap' : 'glass_switch');
    SoundService.instance.playSfx(AppSoundEffect.shutter);
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _isFlipped = flipToBack;
      if (_isFlipped) {
        _showOverlay = true;
      }
    });
    if (MediaQuery.disableAnimationsOf(context)) {
      _flipController.value = flipToBack ? 1.0 : 0.0;
    } else if (flipToBack) {
      _flipController.animateTo(
        1.0,
        duration: const Duration(milliseconds: 360),
        curve: Curves.easeOutBack,
      );
    } else {
      _flipController.animateTo(
        0.0,
        duration: const Duration(milliseconds: 340),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _onPointerDown(PointerDownEvent event) {
    _activePointers += 1;
    if (_activePointers == 1 && !_isFlipped && !_isPopping) {
      _trackingPointer = event.pointer;
      _pointerStartPos = event.position;
      _lastPointerPos = event.position;
      _lastPointerTimeMs = event.timeStamp.inMilliseconds;
      _pointerVelocityY = 0.0;
      _isDraggingFlipUp = false;
      _magneticSnapFired = false;
    } else {
      _trackingPointer = null;
      _isDraggingFlipUp = false;
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_activePointers != 1 ||
        event.pointer != _trackingPointer ||
        _pointerStartPos == null ||
        _isFlipped ||
        _isPopping ||
        _sparkleController.isWandActive ||
        _currentImageScale() > 1.05) {
      return;
    }

    final nowMs = event.timeStamp.inMilliseconds;
    if (_lastPointerPos != null) {
      final dtMs = (nowMs - _lastPointerTimeMs).clamp(1, 200);
      _pointerVelocityY =
          ((event.position.dy - _lastPointerPos!.dy) / dtMs) * 1000.0;
    }
    _lastPointerPos = event.position;
    _lastPointerTimeMs = nowMs;

    final totalDelta = event.position - _pointerStartPos!;
    if (!_isDraggingFlipUp) {
      if (totalDelta.dy < -14.0 &&
          totalDelta.dy.abs() > totalDelta.dx.abs() * 1.15) {
        setState(() {
          _isDraggingFlipUp = true;
        });
      }
      return;
    }

    final screenH = MediaQuery.sizeOf(context).height.clamp(420.0, 1400.0);
    final v = ((-totalDelta.dy - 14.0) / (screenH * 0.40)).clamp(0.0, 1.0);
    _flipController.value = v;
    if (!_magneticSnapFired && v >= 0.42) {
      _magneticSnapFired = true;
      V3HapticsBridge.trigger('magnetic_snap');
    }
  }

  void _onPointerUpOrCancel(int pointerId) {
    _activePointers = (_activePointers - 1).clamp(0, 10);
    if (pointerId != _trackingPointer) {
      return;
    }
    _trackingPointer = null;
    if (!_isDraggingFlipUp) {
      return;
    }
    final bool shouldSnapToBack =
        _flipController.value >= 0.42 || _pointerVelocityY < -420.0;
    setState(() {
      _isDraggingFlipUp = false;
    });
    _snapFlipTo(shouldSnapToBack);
  }

  void _triggerHeartSparkle({Offset? origin}) {
    final currentPhoto = widget.album.photos[_currentIndex];
    V3HapticsBridge.trigger('light_tap');
    SoundService.instance.playSfx(AppSoundEffect.sparkle);
    widget.store.addHearts(currentPhoto.id);

    Offset burstPoint = origin ?? MediaQuery.sizeOf(context).center(Offset.zero);
    if (origin == null) {
      final box =
          _heartButtonKey.currentContext?.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize && box.attached) {
        burstPoint = box.localToGlobal(box.size.center(Offset.zero));
      }
    }
    _sparkleController.burstAt(burstPoint, count: 24);
  }

  void _handleWandStart(LongPressStartDetails details) {
    if (_isFlipped || _isDraggingFlipUp) {
      return;
    }
    final currentPhoto = widget.album.photos[_currentIndex];
    _lastWandHeartPos = details.globalPosition;
    _lastWandHeartMs = DateTime.now().millisecondsSinceEpoch;
    _sparkleController.startWandAt(details.globalPosition);
    V3HapticsBridge.trigger('sparkle_charge');
    SoundService.instance.playSfx(AppSoundEffect.sparkle);
    widget.store.addHearts(currentPhoto.id);
  }

  void _handleWandMove(LongPressMoveUpdateDetails details) {
    if (!_sparkleController.isWandActive) {
      return;
    }
    _sparkleController.moveWandTo(details.globalPosition);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final movedDist = _lastWandHeartPos == null
        ? 999.0
        : (details.globalPosition - _lastWandHeartPos!).distance;
    if (movedDist >= 28.0 && nowMs - _lastWandHeartMs >= 160) {
      _lastWandHeartPos = details.globalPosition;
      _lastWandHeartMs = nowMs;
      V3HapticsBridge.trigger('sparkle_charge');
      widget.store.addHearts(widget.album.photos[_currentIndex].id);
    }
  }

  void _handleWandEnd() {
    if (_sparkleController.isWandActive) {
      _sparkleController.endWand();
    }
    _lastWandHeartPos = null;
  }

  void _submitWhisper() {
    final text = _whisperController.text.trim();
    if (text.isEmpty) {
      return;
    }
    final currentPhoto = widget.album.photos[_currentIndex];
    V3HapticsBridge.trigger('light_tap');
    SoundService.instance.playSfx(AppSoundEffect.sparkle);
    widget.store.addWhisper(
      photoId: currentPhoto.id,
      author: _activeAuthor,
      text: text,
    );
    _whisperController.clear();
    FocusManager.instance.primaryFocus?.unfocus();
    final box = context.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize && box.attached) {
      _sparkleController.burstAt(
        box.localToGlobal(Offset(box.size.width * 0.5, box.size.height * 0.65)),
        count: 18,
      );
    }
  }

  void _exitViewer() {
    if (_isFlipped) {
      _snapFlipTo(false);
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
        (_showOverlay && !_isSlidingDown && !_isPopping && !_isDraggingFlipUp) ||
            _isFlipped;
    final String indexText =
        '${(_currentIndex + 1).toString().padLeft(2, '0')} / ${widget.album.photos.length.toString().padLeft(2, '0')}';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          _exitViewer();
        }
      },
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // 底层实时流光丝绸背景（随 PageView 连续滑动平滑过渡，下拉退场时渐隐透出主页）
          ValueListenableBuilder<Offset>(
            valueListenable: TiltSensorService.instance.tilt,
            builder: (context, tilt, _) {
              return AnimatedBuilder(
                animation: _pageController,
                builder: (context, _) {
                  final double livePage = (_pageController.hasClients &&
                          _pageController.position.haveDimensions)
                      ? (_pageController.page ?? _currentIndex.toDouble())
                      : _currentIndex.toDouble();
                  final palette = VelvetSilkPalette.forPage(
                    widget.album,
                    livePage,
                  );
                  final bgAlpha = (1.0 - _slideProgress * 0.92).clamp(0.0, 1.0);
                  return Opacity(
                    opacity: bgAlpha,
                    child: SilkShaderCanvas(
                      palette: palette,
                      tilt: tilt,
                      tyndallIntensity: _isFlipped ? 0.52 : 0.40,
                    ),
                  );
                },
              );
            },
          ),

          Listener(
            onPointerDown: _onPointerDown,
            onPointerMove: _onPointerMove,
            onPointerUp: (e) => _onPointerUpOrCancel(e.pointer),
            onPointerCancel: (e) => _onPointerUpOrCancel(e.pointer),
            child: ExtendedImageSlidePage(
              key: _slidePageKey,
              slideAxis: SlideAxis.vertical,
              slideType: SlideType.onlyImage,
              resetPageDuration: const Duration(milliseconds: 260),
              slidePageBackgroundHandler: (offset, pageSize) =>
                  Colors.transparent,
              slideScaleHandler: (offset, {ExtendedImageSlidePageState? state}) {
                if (_isFlipped || _isDraggingFlipUp || offset.dy <= 0) {
                  return 1.0;
                }
                final height = MediaQuery.sizeOf(context).height;
                final ratio = (offset.dy / height).clamp(0.0, 0.5);
                return (1.0 - ratio * 0.35).clamp(0.72, 1.0);
              },
              slideOffsetHandler: (offset, {ExtendedImageSlidePageState? state}) {
                if (_isFlipped || _isDraggingFlipUp || offset.dy < 0) {
                  return Offset.zero;
                }
                return offset;
              },
              slideEndHandler: (
                offset, {
                ExtendedImageSlidePageState? state,
                ScaleEndDetails? details,
              }) {
                if (_isFlipped || _isDraggingFlipUp || offset.dy <= 0) {
                  return false;
                }
                final velocityY = details?.velocity.pixelsPerSecond.dy ?? 0.0;
                final shouldPop =
                    offset.dy > 96 || (offset.dy > 42 && velocityY > 550);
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
                final dy = state.offset.dy;
                final pageH = MediaQuery.sizeOf(context).height.clamp(400.0, 1400.0);
                final nextProgress = dy > 0
                    ? (dy / (pageH * 0.42)).clamp(0.0, 1.0)
                    : 0.0;
                final isSlidingDownNow =
                    !_isDraggingFlipUp && state.isSliding && dy > 2.0;
                if ((nextProgress - _slideProgress).abs() > 0.02 ||
                    isSlidingDownNow != _isSlidingDown) {
                  if (mounted) {
                    final canUseHero = isSlidingDownNow
                        ? _shouldUseHeroOnExit(isSlideDismiss: true)
                        : true;
                    setState(() {
                      _slideProgress = nextProgress;
                      _isSlidingDown = isSlidingDownNow;
                      _heroEnabledForSlide = canUseHero;
                    });
                  }
                }
              },
              child: Scaffold(
                backgroundColor: Colors.transparent,
                resizeToAvoidBottomInset: true,
                body: ListenableBuilder(
                  listenable: widget.store,
                  builder: (context, _) {
                    final whispers = widget.store.whispersFor(currentPhoto);

                    return Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        // 3D 物理掀卡容器：复合透视 (rotateX + 微 rotateY + 中点 0.90x 后撤 + 镜面高光扫光)
                        AnimatedBuilder(
                          animation: Listenable.merge(<Listenable>[
                            _flipController,
                            _peekController,
                          ]),
                          builder: (context, _) {
                            final peekV = _peekController.value * 0.045;
                            final v = (_flipController.value + peekV).clamp(
                              0.0,
                              1.0,
                            );
                            final angleX = -v * math.pi;
                            final angleY = math.sin(v * math.pi) * 0.08;
                            final scale =
                                1.0 - 0.10 * math.sin(math.pi * v);
                            final showBack = v > 0.5;

                            final matrix = Matrix4.identity()
                              ..setEntry(3, 2, 0.0011)
                              ..scaleByDouble(scale, scale, 1.0, 1.0)
                              ..rotateX(angleX)
                              ..rotateY(angleY);

                            return Transform(
                              transform: matrix,
                              alignment: Alignment.center,
                              child: showBack
                                  ? Transform(
                                      alignment: Alignment.center,
                                      transform: Matrix4.rotationX(math.pi),
                                      child: ValueListenableBuilder<Offset>(
                                        valueListenable:
                                            TiltSensorService.instance.tilt,
                                        builder: (context, tilt, _) {
                                          return _FloatingCrystalPostcard(
                                            photo: currentPhoto,
                                            whispers: whispers,
                                            activeAuthor: _activeAuthor,
                                            tilt: tilt,
                                            textController: _whisperController,
                                            onAuthorChanged: (author) {
                                              V3HapticsBridge.trigger(
                                                'glass_switch',
                                              );
                                              setState(
                                                () => _activeAuthor = author,
                                              );
                                            },
                                            onSubmit: _submitWhisper,
                                            onFlipBack: () => _snapFlipTo(false),
                                          );
                                        },
                                      ),
                                    )
                                  : Stack(
                                      fit: StackFit.expand,
                                      children: <Widget>[
                                        _buildFrontPhotoPageView(
                                          media,
                                          reduceMotion,
                                        ),
                                        if (v > 0.01 && v < 0.5)
                                          Positioned.fill(
                                            child: IgnorePointer(
                                              child: DecoratedBox(
                                                decoration: BoxDecoration(
                                                  gradient: LinearGradient(
                                                    begin: Alignment(
                                                      -0.6,
                                                      1.2 - v * 3.8,
                                                    ),
                                                    end: Alignment(
                                                      0.6,
                                                      0.4 - v * 3.8,
                                                    ),
                                                    colors: <Color>[
                                                      Colors.transparent,
                                                      Colors.white.withValues(
                                                        alpha: 0.24 *
                                                            math.sin(
                                                              v * math.pi,
                                                            ),
                                                      ),
                                                      AppTheme.accentGold
                                                          .withValues(
                                                        alpha: 0.14 *
                                                            math.sin(
                                                              v * math.pi,
                                                            ),
                                                      ),
                                                      Colors.transparent,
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

                        // 顶部极简透明返回与细字序号（仅在未翻面或顶部控制需要时显示）
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: IgnorePointer(
                            ignoring: !overlayVisible,
                            child: AnimatedOpacity(
                              opacity: overlayVisible ? 1.0 : 0.0,
                              duration: const Duration(milliseconds: 180),
                              child: SafeArea(
                                bottom: false,
                                child: Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(10, 6, 18, 8),
                                  child: Row(
                                    children: <Widget>[
                                      Semantics(
                                        button: true,
                                        label: _isFlipped ? '翻回正面' : '返回影集页',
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
                                      if (!_isFlipped)
                                        Text(
                                          indexText,
                                          style: AppTheme.eyebrowStyle.copyWith(
                                            fontSize: 12,
                                            letterSpacing: 1.6,
                                            color: AppTheme.viewerFg.withValues(
                                              alpha: 0.88,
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

                        // 极简正面底部：左侧短句与天气地点 + 右下 32dp 呼吸香槟星芒 + 最底微光上浮提示条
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
                                        AppTheme.obsidianDeep.withValues(
                                          alpha: 0.82,
                                        ),
                                        AppTheme.obsidianDeep.withValues(
                                          alpha: 0.32,
                                        ),
                                        Colors.transparent,
                                      ],
                                    ),
                                  ),
                                  child: SafeArea(
                                    top: false,
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        20,
                                        26,
                                        18,
                                        10,
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: <Widget>[
                                          Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.end,
                                            children: <Widget>[
                                              Expanded(
                                                child: Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: <Widget>[
                                                    Text(
                                                      '${currentPhoto.timeLabel} · ${currentPhoto.caption}',
                                                      style: AppTheme
                                                          .captionLightStyle
                                                          .copyWith(
                                                        fontSize: 15,
                                                      ),
                                                    ),
                                                    const SizedBox(height: 4),
                                                    Text(
                                                      '${currentPhoto.location} · ${currentPhoto.weatherTag}',
                                                      style: AppTheme
                                                          .secondaryMetaStyle
                                                          .copyWith(
                                                        fontSize: 11.5,
                                                        color: AppTheme
                                                            .viewerFgMuted,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              const SizedBox(width: 12),
                                              ValueListenableBuilder<int>(
                                                valueListenable: widget.store
                                                    .extraHeartListenableFor(
                                                  currentPhoto.id,
                                                ),
                                                builder: (context, extra, _) {
                                                  return _BreathingSparkleBadge(
                                                    key: _heartButtonKey,
                                                    hearts: currentPhoto
                                                            .initialHearts +
                                                        extra,
                                                    onTap: () =>
                                                        _triggerHeartSparkle(),
                                                  );
                                                },
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 10),
                                          Semantics(
                                            button: true,
                                            excludeSemantics: true,
                                            label: '上滑翻面查看悄悄话',
                                            child: GestureDetector(
                                              behavior:
                                                  HitTestBehavior.opaque,
                                              onTap: () => _snapFlipTo(true),
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 24,
                                                  vertical: 6,
                                                ),
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: <Widget>[
                                                    Container(
                                                      width: 28,
                                                      height: 2.5,
                                                      decoration: BoxDecoration(
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(99),
                                                        color: AppTheme
                                                            .accentGold
                                                            .withValues(
                                                          alpha: 0.55,
                                                        ),
                                                      ),
                                                    ),
                                                    const SizedBox(width: 8),
                                                    Text(
                                                      '上滑翻面 (${whispers.length})',
                                                      style: AppTheme
                                                          .secondaryMetaStyle
                                                          .copyWith(
                                                        fontSize: 11,
                                                        letterSpacing: 1.0,
                                                        color: AppTheme
                                                            .viewerFgMuted
                                                            .withValues(
                                                          alpha: 0.78,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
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

                        // 顶层 Additive Glow 星尘与仙女棒流光星轨画布
                        Positioned.fill(
                          child: SparkleBurstOverlay(
                            controller: _sparkleController,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ],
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
      onLongPressStart: _handleWandStart,
      onLongPressMoveUpdate: _handleWandMove,
      onLongPressEnd: (_) => _handleWandEnd(),
      onLongPressCancel: _handleWandEnd,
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
          final gestureKey = _gestureKeys.putIfAbsent(
            index,
            () => GlobalKey<ExtendedImageGestureState>(),
          );

          final imageWidget = ExtendedImage(
            extendedImageGestureKey: gestureKey,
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
                        color: AppTheme.accentGold,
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

          if (reduceMotion) {
            return imageWidget;
          }

          // 0.6x 视差窗帘切页：左离场页以 0.6x 速度滞后退出，叠加轻微景深退让并裁剪视口防越界
          return ClipRect(
            child: AnimatedBuilder(
              animation: _pageController,
              builder: (context, child) {
                final double page = (_pageController.hasClients &&
                        _pageController.position.haveDimensions)
                    ? (_pageController.page ?? _currentIndex.toDouble())
                    : _currentIndex.toDouble();
                final double delta = index - page;
                if (delta >= 0.0 || delta <= -1.0) {
                  return child!;
                }
                final double lagDx = -delta * media.size.width * 0.40;
                final double scale = (1.0 + delta * 0.06).clamp(0.92, 1.0);
                return Transform.translate(
                  offset: Offset(lagDx, 0),
                  child: Transform.scale(
                    scale: scale,
                    child: child,
                  ),
                );
              },
              child: imageWidget,
            ),
          );
        },
      ),
    );
  }
}

class _BreathingSparkleBadge extends StatelessWidget {
  const _BreathingSparkleBadge({
    super.key,
    required this.hearts,
    required this.onTap,
  });

  final int hearts;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: '点亮心动微光，当前 $hearts 次',
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 999,
        rippleColor: AppTheme.accentGold,
        hapticCue: 'light_tap',
        child: Container(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 36),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: Colors.white.withValues(alpha: 0.08),
            border: Border.all(
              color: AppTheme.accentGold.withValues(alpha: 0.36),
              width: 0.9,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(
                Icons.auto_awesome,
                size: 16,
                color: AppTheme.accentGold,
              ),
              const SizedBox(width: 5),
              Text(
                '$hearts',
                style: AppTheme.eyebrowStyle.copyWith(
                  fontSize: 12,
                  letterSpacing: 0.6,
                  color: AppTheme.viewerFg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 背面「悬浮磨砂水晶明信片」：去气泡化杂志引文体 + 细金下划线输入栏。
class _FloatingCrystalPostcard extends StatelessWidget {
  const _FloatingCrystalPostcard({
    required this.photo,
    required this.whispers,
    required this.activeAuthor,
    required this.tilt,
    required this.textController,
    required this.onAuthorChanged,
    required this.onSubmit,
    required this.onFlipBack,
  });

  final PhotoItem photo;
  final List<WhisperNote> whispers;
  final String activeAuthor;
  final Offset tilt;
  final TextEditingController textController;
  final ValueChanged<String> onAuthorChanged;
  final VoidCallback onSubmit;
  final VoidCallback onFlipBack;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return SafeArea(
      child: Center(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            48,
            20,
            math.max(16, media.viewInsets.bottom > 0 ? 12 : 24),
          ),
          child: LiquidGlassContainer(
            borderRadius: 24,
            blurSigma: 24,
            isDark: true,
            tilt: tilt,
            fillColor: const Color(0x961D1721),
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // 顶部邮戳印章与胶片 EXIF
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '${photo.timeLabel} · ${photo.weatherTag}',
                            style: AppTheme.eyebrowStyle.copyWith(
                              fontSize: 11,
                              letterSpacing: 1.6,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            photo.location,
                            style: AppTheme.albumTitleStyle.copyWith(
                              fontSize: 22,
                              letterSpacing: 1.2,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            FilmExifHelper.tagFor(photo),
                            style: AppTheme.secondaryMetaStyle.copyWith(
                              fontSize: 11,
                              letterSpacing: 0.8,
                              color: AppTheme.accentGold.withValues(alpha: 0.72),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Semantics(
                      button: true,
                      label: '翻回正面',
                      child: SpringPressable(
                        onTap: onFlipBack,
                        borderRadius: 999,
                        rippleColor: AppTheme.accentGold,
                        hapticCue: 'glass_switch',
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: AppTheme.accentGold.withValues(alpha: 0.42),
                            ),
                          ),
                          child: const Text(
                            '翻回正面',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppTheme.textPrimary,
                              letterSpacing: 0.8,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Container(
                  height: 0.75,
                  color: AppTheme.accentGold.withValues(alpha: 0.28),
                ),
                const SizedBox(height: 14),

                // 中部杂志引文体悄悄话列表
                Expanded(
                  child: whispers.isEmpty
                      ? Center(
                          child: Text(
                            '写下这一刻想告诉对方的话吧',
                            style: AppTheme.secondaryMetaStyle.copyWith(
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          itemCount: whispers.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 18),
                          itemBuilder: (context, index) {
                            final note = whispers[index];
                            return IntrinsicHeight(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: <Widget>[
                                  Container(
                                    width: 1.5,
                                    color: note.author == '阿泽'
                                        ? AppTheme.accentGold.withValues(
                                            alpha: 0.72,
                                          )
                                        : AppTheme.accentRoseGlow.withValues(
                                            alpha: 0.72,
                                          ),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        Text(
                                          note.text,
                                          style: AppTheme.chapterQuoteStyle
                                              .copyWith(
                                            fontSize: 15,
                                            height: 1.6,
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        Align(
                                          alignment: Alignment.centerRight,
                                          child: Text(
                                            '— ${note.author} · ${note.timeLabel}',
                                            style: AppTheme.secondaryMetaStyle
                                                .copyWith(
                                              fontSize: 11.5,
                                              color: AppTheme.accentGold
                                                  .withValues(alpha: 0.85),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),

                const SizedBox(height: 12),

                // 底部无框细金下划线输入栏
                Container(
                  padding: const EdgeInsets.only(bottom: 4),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: AppTheme.accentGold.withValues(alpha: 0.55),
                        width: 1.0,
                      ),
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onAuthorChanged(
                          activeAuthor == '小满' ? '阿泽' : '小满',
                        ),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          child: Text(
                            activeAuthor,
                            style: AppTheme.eyebrowStyle.copyWith(
                              fontSize: 12,
                              letterSpacing: 1.0,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: TextField(
                          controller: textController,
                          style: AppTheme.bodyStyle.copyWith(fontSize: 14),
                          cursorColor: AppTheme.accentGold,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => onSubmit(),
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            hintText: '写一句此刻想说的话…',
                            hintStyle: AppTheme.secondaryMetaStyle.copyWith(
                              fontSize: 13,
                              color: AppTheme.textSecondary.withValues(
                                alpha: 0.58,
                              ),
                            ),
                          ),
                        ),
                      ),
                      SpringPressable(
                        onTap: onSubmit,
                        borderRadius: 999,
                        rippleColor: AppTheme.accentGold,
                        hapticCue: 'light_tap',
                        child: const Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          child: Text(
                            '记下',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: AppTheme.accentGold,
                              letterSpacing: 1.2,
                            ),
                          ),
                        ),
                      ),
                    ],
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
