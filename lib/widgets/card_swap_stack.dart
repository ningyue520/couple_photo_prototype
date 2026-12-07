import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/haptics_service.dart';
import '../services/sound_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../utils/image_providers.dart';

/// V11.5 平正白边扇形叠牌预览舞台：
/// - 根据传入 `width / height` 动态派生单牌尺寸与递进步进，确保 4 张叠牌总包络严格落在容器内不越界；
/// - 前排主图零切变、零倾斜（移除 `skewY`），后排采用极克制的平正扇形递进，彻底消除竖版截屏与文字锯齿发糊；
/// - 最前张卡片支持轻点抽牌及垂直橡皮筋轻拨，抽牌瞬间绘制顺序立刻沉底，
///   其余卡片丝滑向前提补，同时通过 [onFrontPhotoChanged] 联动右侧文字。
class CardSwapStack extends StatefulWidget {
  const CardSwapStack({
    super.key,
    required this.photos,
    required this.theme,
    required this.screenWidth,
    required this.devicePixelRatio,
    this.onFrontPhotoChanged,
    this.onSingleCardTap,
    this.width = 124.0,
    this.height = 130.0,
    this.soundEnabled = true,
    this.onHapticCue,
    this.onSoundEffect,
  });

  /// 拖拽越过切换门槛触发蓄力微震（`preDetentTension`）的距离阈值（22dp）。
  static const double swapDragThreshold = 22.0;

  /// 迟滞回退重武装阈值（14dp），防止边界抖动反复触发蓄力震动。
  static const double preDetentRearmThreshold = 14.0;

  final List<PhotoItem> photos;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double devicePixelRatio;
  final ValueChanged<int>? onFrontPhotoChanged;
  final VoidCallback? onSingleCardTap;
  final double width;
  final double height;
  final bool soundEnabled;
  final ValueChanged<HapticCue>? onHapticCue;
  final ValueChanged<AppSoundEffect>? onSoundEffect;

  @override
  State<CardSwapStack> createState() => _CardSwapStackState();
}

class _CardSwapStackState extends State<CardSwapStack>
    with TickerProviderStateMixin {
  static const int _maxStackCards = 4;
  static const double _stepZ = 20.0;
  static const double _fanStepRad = 0.024; // ~1.38 deg/layer，仅作用于后排，前排严格 0° 平正

  double? _cachedWidth;
  double? _cachedHeight;

  ({
    double cardWidth,
    double cardHeight,
    double baseLeft,
    double baseBottom,
    double stepX,
    double stepY,
  }) _resolveMetrics() {
    final double w = widget.width.isFinite && widget.width > 40.0
        ? widget.width
        : 124.0;
    final double h = widget.height.isFinite && widget.height > 40.0
        ? widget.height
        : 130.0;
    final int offsetLayers = _maxStackCards - 1; // 3 步递进包络
    const double edgePad = 3.0;
    const double rotGuardX = 3.0;
    const double rotGuardY = 3.0;

    final double stepX = (w * 0.068).clamp(5.0, 9.5);
    final double stepY = (h * 0.048).clamp(3.8, 6.5);
    final double maxCardW = math.max(
      36.0,
      w - edgePad - rotGuardX - stepX * offsetLayers,
    );
    final double maxCardH = math.max(
      40.0,
      h - edgePad - rotGuardY - stepY * offsetLayers,
    );

    // 保持清晰舒适的相纸画幅（不会过扁或过细），并把剩余空间均匀居中于容器内
    final double cardW = maxCardW.clamp(36.0, maxCardH * 1.15);
    final double cardH = maxCardH.clamp(40.0, cardW * 1.32);
    final double totalEnvelopeW = cardW + stepX * offsetLayers + rotGuardX;
    final double totalEnvelopeH = cardH + stepY * offsetLayers + rotGuardY;
    final double baseLeft = math.max(
      edgePad,
      (w - totalEnvelopeW) * 0.5,
    );
    final double baseBottom = math.max(
      edgePad,
      (h - totalEnvelopeH) * 0.5,
    );

    return (
      cardWidth: cardW,
      cardHeight: cardH,
      baseLeft: baseLeft,
      baseBottom: baseBottom,
      stepX: stepX,
      stepY: stepY,
    );
  }

  late final AnimationController _swapCtrl;
  late final CurvedAnimation _swapCurve;
  late final AnimationController _snapCtrl;
  late final Listenable _animListenable;

  List<PhotoItem> _visiblePhotos = const <PhotoItem>[];
  List<Widget> _cachedCardSlabs = const <Widget>[];
  bool? _cachedIsLight;
  GalleryThemeId? _cachedThemeId;
  double? _cachedScreenWidth;
  double? _cachedDpr;

  List<int> _order = <int>[];
  Map<int, double> _fromSlots = <int, double>{};
  Map<int, Offset> _fromExtraOffsets = <int, Offset>{};
  Map<int, double> _fromExtraRots = <int, double>{};
  int? _exitingPhotoIdx;
  final ValueNotifier<Offset> _dragOffsetNotifier = ValueNotifier<Offset>(
    Offset.zero,
  );
  Offset _snapStartOffset = Offset.zero;
  double _rawDragDy = 0.0;
  double _dragVelocityY = 0.0;
  bool _isDragging = false;
  bool _preDetentArmed = true;

  void _emitHaptic(HapticCue cue) {
    if (widget.onHapticCue != null) {
      widget.onHapticCue!(cue);
    } else {
      unawaited(HapticsService.instance.trigger(cue));
    }
  }

  void _emitPaperFlipSound() {
    if (!widget.soundEnabled) return;
    if (widget.onSoundEffect != null) {
      widget.onSoundEffect!(AppSoundEffect.paperFlip);
    } else {
      unawaited(SoundService.instance.playSfx(AppSoundEffect.paperFlip));
    }
  }

  @override
  void initState() {
    super.initState();
    _swapCtrl = AnimationController(
      vsync: this,
      duration: AppMotion.cardSwap,
      value: 1.0,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          _exitingPhotoIdx = null;
          _fromSlots = <int, double>{
            for (int k = 0; k < _order.length; k++) _order[k]: k.toDouble(),
          };
          _fromExtraOffsets = <int, Offset>{};
          _fromExtraRots = <int, double>{};
        }
      });
    _swapCurve = CurvedAnimation(
      parent: _swapCtrl,
      curve: AppMotion.swapCurve,
    );
    _snapCtrl = AnimationController(
      vsync: this,
      duration: AppMotion.quickSwitch,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          _dragOffsetNotifier.value = Offset.zero;
        }
      });
    _animListenable = Listenable.merge(<Listenable>[
      _swapCurve,
      _snapCtrl,
      _dragOffsetNotifier,
    ]);
    _syncPhotos(notifyReset: false);
  }

  @override
  void didUpdateWidget(covariant CardSwapStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_samePhotoPrefix(oldWidget.photos, widget.photos)) {
      _syncPhotos(notifyReset: true);
    }
  }

  void _ensureCardSlabs({
    required Color slabBg,
    required Color hairlineBorder,
    required bool isLight,
    required GalleryThemePack pack,
    required double cardWidth,
  }) {
    final bool needsRebuild = _cachedCardSlabs.length != _visiblePhotos.length ||
        _cachedIsLight != isLight ||
        _cachedThemeId != pack.id ||
        _cachedScreenWidth != widget.screenWidth ||
        _cachedDpr != widget.devicePixelRatio ||
        _cachedWidth != widget.width ||
        _cachedHeight != widget.height;
    if (!needsRebuild) return;

    _cachedIsLight = isLight;
    _cachedThemeId = pack.id;
    _cachedScreenWidth = widget.screenWidth;
    _cachedDpr = widget.devicePixelRatio;
    _cachedWidth = widget.width;
    _cachedHeight = widget.height;
    final double slabOuterRadius = (pack.cardRadius * 0.64).clamp(6.0, 15.0);
    final double slabInnerRadius = (slabOuterRadius - 2.0).clamp(2.0, 13.0);
    final double decodeWidth = math.max(
      widget.screenWidth * 0.35,
      cardWidth * 1.6,
    );

    _cachedCardSlabs = List<Widget>.generate(_visiblePhotos.length, (idx) {
      final photo = _visiblePhotos[idx];
      final Widget imageWidget = Image(
        image: PhotoImageProviders.stillForTier(
          photo.assetPath,
          tier: PhotoDecodeTier.editorialCard,
          logicalScreenWidth: decodeWidth,
          devicePixelRatio: widget.devicePixelRatio,
          isAnimated: photo.isAnimatedImage,
          sha256: photo.sha256,
        ),
        fit: BoxFit.cover,
        alignment: photo.smartAlignment,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
      );
      return RepaintBoundary(
        child: _SlabFrame(
          slabBg: slabBg,
          hairlineBorder: hairlineBorder,
          shadowInk: pack.opticalShadowInk,
          outerRadius: slabOuterRadius,
          innerRadius: slabInnerRadius,
          isFront: true,
          child: photo.isMotion
              ? Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    imageWidget,
                    Positioned(
                      top: 5,
                      left: 5,
                      right: 5,
                      child: IgnorePointer(
                        child: Align(
                          alignment: Alignment.topLeft,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: _CardSwapMotionBadge(photo: photo),
                          ),
                        ),
                      ),
                    ),
                  ],
                )
              : imageWidget,
        ),
      );
    }, growable: false);
  }

  bool _samePhotoPrefix(List<PhotoItem> a, List<PhotoItem> b) {
    final lenA = math.min(a.length, _maxStackCards);
    final lenB = math.min(b.length, _maxStackCards);
    if (lenA != lenB) return false;
    for (int i = 0; i < lenA; i++) {
      if (a[i].id != b[i].id ||
          a[i].assetPath != b[i].assetPath ||
          a[i].mediaType != b[i].mediaType ||
          a[i].focusX != b[i].focusX ||
          a[i].focusY != b[i].focusY) {
        return false;
      }
    }
    return true;
  }

  void _syncPhotos({required bool notifyReset}) {
    _visiblePhotos = widget.photos.take(_maxStackCards).toList(growable: false);
    _cachedCardSlabs = const <Widget>[];
    final count = _visiblePhotos.length;
    _order = List<int>.generate(count, (i) => i);
    _fromSlots = <int, double>{
      for (int k = 0; k < _order.length; k++) _order[k]: k.toDouble(),
    };
    _fromExtraOffsets = <int, Offset>{};
    _fromExtraRots = <int, double>{};
    _exitingPhotoIdx = null;
    _dragOffsetNotifier.value = Offset.zero;
    _snapStartOffset = Offset.zero;
    _rawDragDy = 0.0;
    _isDragging = false;
    _preDetentArmed = true;
    _swapCtrl.value = 1.0;
    if (notifyReset && count > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onFrontPhotoChanged?.call(0);
      });
    }
  }

  @override
  void dispose() {
    _dragOffsetNotifier.dispose();
    _swapCurve.dispose();
    _swapCtrl.dispose();
    _snapCtrl.dispose();
    super.dispose();
  }

  double _tanh(double x) {
    final double clamped = x.clamp(-10.0, 10.0);
    final double e2x = math.exp(2.0 * clamped);
    return (e2x - 1.0) / (e2x + 1.0);
  }

  double _rubberBand(double d) => 42.0 * _tanh(d / 42.0);

  Offset _currentLiveDragOffset() => _snapCtrl.isAnimating
      ? Offset.lerp(
          _snapStartOffset,
          Offset.zero,
          Curves.easeOutCubic.transform(_snapCtrl.value),
        )!
      : _dragOffsetNotifier.value;

  ({Offset offset, double rot}) _extraTransformForCard(
    int photoIdx,
    double t, {
    required bool isFrontNow,
    required Offset liveDragOffset,
  }) {
    if (isFrontNow && (_isDragging || _snapCtrl.isAnimating)) {
      return (offset: liveDragOffset, rot: liveDragOffset.dy * 0.0022);
    }
    if (t >= 1.0) {
      return (offset: Offset.zero, rot: 0.0);
    }
    final Offset startOffset = _fromExtraOffsets[photoIdx] ?? Offset.zero;
    final double startRot = _fromExtraRots[photoIdx] ?? 0.0;
    final Offset baseOffset = Offset.lerp(startOffset, Offset.zero, t)!;
    final double baseRot = lerpDouble(startRot, 0.0, t) ?? 0.0;
    if (photoIdx == _exitingPhotoIdx) {
      final double arc = math.sin(math.pi * t);
      return (
        offset: baseOffset + Offset(-14.0 * arc, 0.0),
        rot: baseRot - 0.06 * arc,
      );
    }
    return (offset: baseOffset, rot: baseRot);
  }

  void _swap({Offset releaseOffset = Offset.zero}) {
    if (_visiblePhotos.length < 2) {
      widget.onSingleCardTap?.call();
      return;
    }
    // 动画进度 >= 0.35 时允许可打断连抽接力切换下一张。
    if (_swapCtrl.isAnimating && _swapCtrl.value < 0.35) return;

    final double curT = _swapCtrl.isAnimating ? _swapCurve.value : 1.0;
    final Offset liveDrag = _currentLiveDragOffset();
    final Map<int, double> nextFromSlots = <int, double>{};
    final Map<int, Offset> nextFromExtraOffsets = <int, Offset>{};
    final Map<int, double> nextFromExtraRots = <int, double>{};
    for (int k = 0; k < _order.length; k++) {
      final int photoIdx = _order[k];
      final double startSlot = _fromSlots[photoIdx] ?? k.toDouble();
      nextFromSlots[photoIdx] =
          lerpDouble(startSlot, k.toDouble(), curT) ?? k.toDouble();
      final extra = _extraTransformForCard(
        photoIdx,
        curT,
        isFrontNow: k == 0,
        liveDragOffset: liveDrag,
      );
      nextFromExtraOffsets[photoIdx] = extra.offset;
      nextFromExtraRots[photoIdx] = extra.rot;
    }

    _snapCtrl.stop();
    _emitHaptic(HapticCue.polaroidDrop);
    _emitPaperFlipSound();
    final int outgoing = _order.first;
    if (releaseOffset != Offset.zero) {
      nextFromExtraOffsets[outgoing] = releaseOffset;
      nextFromExtraRots[outgoing] = releaseOffset.dy * 0.0022;
    }
    setState(() {
      _fromSlots = nextFromSlots;
      _fromExtraOffsets = nextFromExtraOffsets;
      _fromExtraRots = nextFromExtraRots;
      _exitingPhotoIdx = outgoing;
      _order = <int>[..._order.sublist(1), outgoing];
      _snapStartOffset = Offset.zero;
      _rawDragDy = 0.0;
      _isDragging = false;
      _preDetentArmed = true;
    });
    _dragOffsetNotifier.value = Offset.zero;
    widget.onFrontPhotoChanged?.call(_order.first);

    if (AppMotion.reduceMotionOf(context)) {
      _swapCtrl.value = 1.0;
      _exitingPhotoIdx = null;
      _fromSlots = <int, double>{
        for (int k = 0; k < _order.length; k++) _order[k]: k.toDouble(),
      };
      _fromExtraOffsets = <int, Offset>{};
      _fromExtraRots = <int, double>{};
    } else {
      _swapCtrl.forward(from: 0.0);
    }
  }

  void _handleVerticalDragStart(DragStartDetails details) {
    if (_visiblePhotos.length < 2 ||
        (_swapCtrl.isAnimating && _swapCtrl.value < 0.35)) {
      return;
    }
    _snapCtrl.stop();
    _isDragging = true;
    _rawDragDy = 0.0;
    _dragVelocityY = 0.0;
    _preDetentArmed = true;
    _dragOffsetNotifier.value = Offset.zero;
  }

  void _handleVerticalDragUpdate(DragUpdateDetails details) {
    if (!_isDragging || _visiblePhotos.length < 2) return;
    _rawDragDy += details.delta.dy;
    final double absDist = _rawDragDy.abs();
    if (_preDetentArmed && absDist >= CardSwapStack.swapDragThreshold) {
      _preDetentArmed = false;
      _emitHaptic(HapticCue.preDetentTension);
    } else if (!_preDetentArmed &&
        absDist <= CardSwapStack.preDetentRearmThreshold) {
      _preDetentArmed = true;
    }
    _dragVelocityY = details.primaryDelta ?? details.delta.dy;
    _dragOffsetNotifier.value = Offset(0, _rubberBand(_rawDragDy));
  }

  void _snapBackDrag() {
    _isDragging = false;
    _rawDragDy = 0.0;
    _preDetentArmed = true;
    if (AppMotion.reduceMotionOf(context)) {
      _snapCtrl.stop();
      _snapStartOffset = Offset.zero;
      _dragOffsetNotifier.value = Offset.zero;
      return;
    }
    _snapStartOffset = _dragOffsetNotifier.value;
    _snapCtrl.forward(from: 0.0);
  }

  void _handleVerticalDragEnd(DragEndDetails details) {
    if (!_isDragging) return;
    final double vy = details.primaryVelocity ?? (_dragVelocityY * 45.0);
    final double dist = _rawDragDy.abs();
    if (dist >= CardSwapStack.swapDragThreshold || vy.abs() >= 320.0) {
      _swap(releaseOffset: _dragOffsetNotifier.value);
      return;
    }
    _snapBackDrag();
  }

  void _handleVerticalDragCancel() {
    if (!_isDragging) return;
    _snapBackDrag();
  }

  Matrix4 _slotTransform(
    double slotIndex, {
    required double stepX,
    required double stepY,
    Offset extraOffset = Offset.zero,
    double extraRotateZ = 0.0,
  }) {
    final double dx = slotIndex * stepX + extraOffset.dx;
    final double dy = -slotIndex * stepY + extraOffset.dy;
    final double dz = -slotIndex * _stepZ;
    final double scale = (1.0 - slotIndex * 0.045).clamp(0.80, 1.0);
    // 前排 slotIndex == 0 严格 0° 平正呈现，后排轻度扇形展开，完全移除导致文字糊块的 skewY。
    final double totalRotateZ = slotIndex * _fanStepRad + extraRotateZ;

    final matrix = Matrix4.identity()
      ..setEntry(3, 2, 0.0008)
      ..translateByDouble(dx, dy, dz, 1.0);

    if (totalRotateZ.abs() > 0.0001) {
      matrix.rotateZ(totalRotateZ);
    }
    matrix.scaleByDouble(scale, scale, 1.0, 1.0);
    return matrix;
  }

  @override
  Widget build(BuildContext context) {
    final pack = widget.theme.pack;
    final bool isLight = widget.theme.isLight;
    final Color slabBg = pack.paperSurface;
    final Color hairlineBorder =
        isLight ? const Color(0x1F211C18) : const Color(0x28F0EAE1);
    final double slabOuterRadius = (pack.cardRadius * 0.64).clamp(6.0, 15.0);
    final double slabInnerRadius = (slabOuterRadius - 2.0).clamp(2.0, 13.0);
    final metrics = _resolveMetrics();

    if (_visiblePhotos.isEmpty) {
      return Semantics(
        button: true,
        excludeSemantics: true,
        label: '查看相册',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onSingleCardTap,
          child: SizedBox(
            width: widget.width,
            height: widget.height,
            child: Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                Positioned(
                  left: metrics.baseLeft,
                  bottom: metrics.baseBottom,
                  width: metrics.cardWidth,
                  height: metrics.cardHeight,
                  child: Transform(
                    alignment: Alignment.center,
                    transform: _slotTransform(
                      1.0,
                      stepX: metrics.stepX,
                      stepY: metrics.stepY,
                    ),
                    child: _SlabFrame(
                      slabBg: slabBg.withValues(alpha: 0.72),
                      hairlineBorder: hairlineBorder,
                      shadowInk: pack.opticalShadowInk,
                      outerRadius: slabOuterRadius,
                      innerRadius: slabInnerRadius,
                      isFront: false,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: widget.theme.surfaceSecondary.withValues(
                            alpha: 0.45,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: metrics.baseLeft,
                  bottom: metrics.baseBottom,
                  width: metrics.cardWidth,
                  height: metrics.cardHeight,
                  child: Transform(
                    alignment: Alignment.center,
                    transform: _slotTransform(
                      0.0,
                      stepX: metrics.stepX,
                      stepY: metrics.stepY,
                    ),
                    child: _SlabFrame(
                      slabBg: slabBg,
                      hairlineBorder: hairlineBorder,
                      shadowInk: pack.opticalShadowInk,
                      outerRadius: slabOuterRadius,
                      innerRadius: slabInnerRadius,
                      isFront: true,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: <Color>[
                              widget.theme.surfaceSecondary,
                              widget.theme.surfacePrimary,
                            ],
                          ),
                        ),
                        child: Center(
                          child: Icon(
                            Icons.photo_library_outlined,
                            size: 26,
                            color: widget.theme.textSecondary.withValues(
                              alpha: 0.75,
                            ),
                          ),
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

    final bool canSwap = _visiblePhotos.length >= 2;
    _ensureCardSlabs(
      slabBg: slabBg,
      hairlineBorder: hairlineBorder,
      isLight: isLight,
      pack: pack,
      cardWidth: metrics.cardWidth,
    );

    return RepaintBoundary(
      child: Semantics(
        button: true,
        excludeSemantics: true,
        label: canSwap ? '切换预览照片' : '查看相册',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: canSwap ? () => _swap() : widget.onSingleCardTap,
          onVerticalDragStart: canSwap ? _handleVerticalDragStart : null,
          onVerticalDragUpdate: canSwap ? _handleVerticalDragUpdate : null,
          onVerticalDragEnd: canSwap ? _handleVerticalDragEnd : null,
          onVerticalDragCancel: canSwap ? _handleVerticalDragCancel : null,
          child: SizedBox(
            width: widget.width,
            height: widget.height,
            child: AnimatedBuilder(
              animation: _animListenable,
              builder: (context, _) {
                final double t = _swapCurve.value;
                final Offset liveDragOffset = _currentLiveDragOffset();
                // 绘制顺序由后往前（Stack 先绘制后排，再覆盖前排）
                final List<Widget> stackChildren = <Widget>[];

                if (_visiblePhotos.length == 1) {
                  // 单张照片时在底部垫一张实体相纸底卡，保留层叠装帧感
                  stackChildren.add(
                    Positioned(
                      left: metrics.baseLeft,
                      bottom: metrics.baseBottom,
                      width: metrics.cardWidth,
                      height: metrics.cardHeight,
                      child: Transform(
                        alignment: Alignment.center,
                        transform: _slotTransform(
                          1.0,
                          stepX: metrics.stepX,
                          stepY: metrics.stepY,
                        ),
                        child: _SlabFrame(
                          slabBg: slabBg.withValues(alpha: 0.76),
                          hairlineBorder: hairlineBorder,
                          shadowInk: pack.opticalShadowInk,
                          outerRadius: slabOuterRadius,
                          innerRadius: slabInnerRadius,
                          isFront: false,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: widget.theme.surfaceSecondary.withValues(
                                alpha: 0.35,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }

                for (int k = _order.length - 1; k >= 0; k--) {
                  final int photoIdx = _order[k];
                  final double fromSlot = _fromSlots[photoIdx] ?? k.toDouble();
                  final double toSlot = k.toDouble();
                  final double animSlot =
                      lerpDouble(fromSlot, toSlot, t) ?? toSlot;

                  final bool isFrontNow = k == 0;
                  final extra = _extraTransformForCard(
                    photoIdx,
                    t,
                    isFrontNow: isFrontNow,
                    liveDragOffset: liveDragOffset,
                  );

                  final photo = _visiblePhotos[photoIdx];
                  stackChildren.add(
                    Positioned(
                      key: ValueKey<String>('csw_card_${photo.id}_$photoIdx'),
                      left: metrics.baseLeft,
                      bottom: metrics.baseBottom,
                      width: metrics.cardWidth,
                      height: metrics.cardHeight,
                      child: Transform(
                        alignment: Alignment.center,
                        transform: _slotTransform(
                          animSlot,
                          stepX: metrics.stepX,
                          stepY: metrics.stepY,
                          extraOffset: extra.offset,
                          extraRotateZ: extra.rot,
                        ),
                        child: _cachedCardSlabs[photoIdx],
                      ),
                    ),
                  );
                }

                return Stack(
                  clipBehavior: Clip.none,
                  children: stackChildren,
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _SlabFrame extends StatelessWidget {
  const _SlabFrame({
    required this.slabBg,
    required this.hairlineBorder,
    required this.shadowInk,
    required this.outerRadius,
    required this.innerRadius,
    required this.isFront,
    required this.child,
  });

  final Color slabBg;
  final Color hairlineBorder;
  final Color shadowInk;
  final double outerRadius;
  final double innerRadius;
  final bool isFront;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        color: slabBg,
        borderRadius: BorderRadius.circular(outerRadius),
        border: Border.all(color: hairlineBorder, width: 1.0),
        boxShadow: isFront
            ? <BoxShadow>[
                BoxShadow(
                  color: shadowInk.withValues(alpha: 0.07),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(innerRadius),
        child: child,
      ),
    );
  }
}

class _CardSwapMotionBadge extends StatelessWidget {
  const _CardSwapMotionBadge({required this.photo});

  final PhotoItem photo;

  @override
  Widget build(BuildContext context) {
    final isLive = photo.isLivePhoto;
    final label = photo.motionBadgeLabel ?? (isLive ? 'LIVE' : 'GIF');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 1.8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: const Color(0x82161412),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.24),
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
            size: 8.5,
            color: Colors.white.withValues(alpha: 0.94),
          ),
          const SizedBox(width: 2),
          Text(
            label,
            maxLines: 1,
            textScaler: TextScaler.noScaling,
            style: TextStyle(
              fontSize: 7.5,
              fontWeight: FontWeight.w600,
              height: 1.05,
              letterSpacing: 0.45,
              color: Colors.white.withValues(alpha: 0.94),
            ),
          ),
        ],
      ),
    );
  }
}
