import 'dart:math' as math;
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../utils/image_providers.dart';

/// Bencho 风格 3D 纵深斜切叠牌预览舞台：
/// - 忠实复刻 `skewY(6deg)` + 纵深递进槽位 + 同心圆角极细发丝相纸框；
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
  });

  final List<PhotoItem> photos;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double devicePixelRatio;
  final ValueChanged<int>? onFrontPhotoChanged;
  final VoidCallback? onSingleCardTap;
  final double width;
  final double height;

  @override
  State<CardSwapStack> createState() => _CardSwapStackState();
}

class _CardSwapStackState extends State<CardSwapStack>
    with TickerProviderStateMixin {
  static const int _maxStackCards = 4;
  static const double _cardWidth = 84.0;
  static const double _cardHeight = 104.0;
  static const double _baseLeft = 4.0;
  static const double _baseBottom = 4.0;
  static const double _stepX = 12.0;
  static const double _stepY = 8.0;
  static const double _stepZ = 24.0;
  static const double _skewRad = 0.104719755; // ~6 deg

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
  Offset _dragOffset = Offset.zero;
  Offset _snapStartOffset = Offset.zero;
  double _dragVelocityY = 0.0;
  bool _isDragging = false;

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
          _dragOffset = Offset.zero;
        }
      });
    _animListenable = Listenable.merge(<Listenable>[_swapCurve, _snapCtrl]);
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
  }) {
    final bool needsRebuild = _cachedCardSlabs.length != _visiblePhotos.length ||
        _cachedIsLight != isLight ||
        _cachedThemeId != pack.id ||
        _cachedScreenWidth != widget.screenWidth ||
        _cachedDpr != widget.devicePixelRatio;
    if (!needsRebuild) return;

    _cachedIsLight = isLight;
    _cachedThemeId = pack.id;
    _cachedScreenWidth = widget.screenWidth;
    _cachedDpr = widget.devicePixelRatio;
    final double slabOuterRadius = pack.usesHardEditorialOutline
        ? pack.cardRadius
        : (pack.cardRadius * 0.68).clamp(5.5, 16.0);
    final double slabInnerRadius = (slabOuterRadius - 2.0).clamp(1.5, 13.5);
    final bool hardOutline = pack.usesHardEditorialOutline;

    _cachedCardSlabs = List<Widget>.generate(_visiblePhotos.length, (idx) {
      final photo = _visiblePhotos[idx];
      final Widget imageWidget = Image(
        image: PhotoImageProviders.stillForTier(
          photo.assetPath,
          tier: PhotoDecodeTier.editorialCard,
          logicalScreenWidth: widget.screenWidth * 0.35,
          devicePixelRatio: widget.devicePixelRatio,
          isAnimated: photo.isAnimatedImage,
        ),
        fit: BoxFit.cover,
        gaplessPlayback: true,
      );
      return RepaintBoundary(
        child: _SlabFrame(
          slabBg: slabBg,
          hairlineBorder: hairlineBorder,
          outerRadius: slabOuterRadius,
          innerRadius: slabInnerRadius,
          hardOutline: hardOutline,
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
          a[i].mediaType != b[i].mediaType) {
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
    _dragOffset = Offset.zero;
    _snapStartOffset = Offset.zero;
    _isDragging = false;
    _swapCtrl.value = 1.0;
    if (notifyReset && count > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onFrontPhotoChanged?.call(0);
      });
    }
  }

  @override
  void dispose() {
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
      : _dragOffset;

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
    V3HapticsBridge.trigger('glass_switch');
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
      _dragOffset = Offset.zero;
      _snapStartOffset = Offset.zero;
      _isDragging = false;
    });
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
    setState(() {
      _isDragging = true;
      _dragOffset = Offset.zero;
      _dragVelocityY = 0.0;
    });
  }

  void _handleVerticalDragUpdate(DragUpdateDetails details) {
    if (!_isDragging || _visiblePhotos.length < 2) return;
    final nextDy = _dragOffset.dy + details.delta.dy;
    setState(() {
      _dragOffset = Offset(0, _rubberBand(nextDy));
      _dragVelocityY = details.primaryDelta ?? details.delta.dy;
    });
  }

  void _snapBackDrag() {
    _isDragging = false;
    if (AppMotion.reduceMotionOf(context)) {
      _snapCtrl.stop();
      setState(() {
        _dragOffset = Offset.zero;
        _snapStartOffset = Offset.zero;
      });
      return;
    }
    _snapStartOffset = _dragOffset;
    _snapCtrl.forward(from: 0.0);
  }

  void _handleVerticalDragEnd(DragEndDetails details) {
    if (!_isDragging) return;
    final double vy = details.primaryVelocity ?? (_dragVelocityY * 45.0);
    final double dist = _dragOffset.dy.abs();
    if (dist >= 30.0 || vy.abs() >= 320.0) {
      _swap(releaseOffset: _dragOffset);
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
    Offset extraOffset = Offset.zero,
    double extraRotateZ = 0.0,
  }) {
    final double dx = slotIndex * _stepX + extraOffset.dx;
    final double dy = -slotIndex * _stepY + extraOffset.dy;
    final double dz = -slotIndex * _stepZ;
    final double scale = (1.0 - slotIndex * 0.045).clamp(0.80, 1.0);

    final matrix = Matrix4.identity()
      ..setEntry(3, 2, 0.001)
      ..translateByDouble(dx, dy, dz, 1.0)
      ..multiply(Matrix4.skewY(_skewRad));

    if (extraRotateZ.abs() > 0.0001) {
      matrix.rotateZ(extraRotateZ);
    }
    matrix.scaleByDouble(scale, scale, 1.0, 1.0);
    return matrix;
  }

  @override
  Widget build(BuildContext context) {
    final pack = widget.theme.pack;
    final bool isLight = widget.theme.isLight;
    final Color slabBg = pack.paperSurface;
    final Color hairlineBorder = pack.usesHardEditorialOutline
        ? pack.cardBorder
        : (isLight ? const Color(0x1F211C18) : const Color(0x28F0EAE1));
    final double slabOuterRadius = pack.usesHardEditorialOutline
        ? pack.cardRadius
        : (pack.cardRadius * 0.68).clamp(5.5, 16.0);
    final double slabInnerRadius = (slabOuterRadius - 2.0).clamp(1.5, 13.5);
    final bool hardOutline = pack.usesHardEditorialOutline;

    if (_visiblePhotos.isEmpty) {
      return Semantics(
        button: true,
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
                  left: _baseLeft,
                  bottom: _baseBottom,
                  width: _cardWidth,
                  height: _cardHeight,
                  child: Transform(
                    alignment: Alignment.center,
                    transform: _slotTransform(1.0),
                    child: _SlabFrame(
                      slabBg: slabBg.withValues(alpha: 0.72),
                      hairlineBorder: hairlineBorder,
                      outerRadius: slabOuterRadius,
                      innerRadius: slabInnerRadius,
                      hardOutline: hardOutline,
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
                  left: _baseLeft,
                  bottom: _baseBottom,
                  width: _cardWidth,
                  height: _cardHeight,
                  child: Transform(
                    alignment: Alignment.center,
                    transform: _slotTransform(0.0),
                    child: _SlabFrame(
                      slabBg: slabBg,
                      hairlineBorder: hairlineBorder,
                      outerRadius: slabOuterRadius,
                      innerRadius: slabInnerRadius,
                      hardOutline: hardOutline,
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
    );

    return RepaintBoundary(
      child: Semantics(
        button: true,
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
                      left: _baseLeft,
                      bottom: _baseBottom,
                      width: _cardWidth,
                      height: _cardHeight,
                      child: Transform(
                        alignment: Alignment.center,
                        transform: _slotTransform(1.0),
                        child: _SlabFrame(
                          slabBg: slabBg.withValues(alpha: 0.76),
                          hairlineBorder: hairlineBorder,
                          outerRadius: slabOuterRadius,
                          innerRadius: slabInnerRadius,
                          hardOutline: hardOutline,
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
                      left: _baseLeft,
                      bottom: _baseBottom,
                      width: _cardWidth,
                      height: _cardHeight,
                      child: Transform(
                        alignment: Alignment.center,
                        transform: _slotTransform(
                          animSlot,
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
    required this.outerRadius,
    required this.innerRadius,
    required this.hardOutline,
    required this.isFront,
    required this.child,
  });

  final Color slabBg;
  final Color hairlineBorder;
  final double outerRadius;
  final double innerRadius;
  final bool hardOutline;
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
        boxShadow: isFront && !hardOutline
            ? <BoxShadow>[
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.07),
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
