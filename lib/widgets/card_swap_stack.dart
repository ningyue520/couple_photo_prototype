import 'dart:math' as math;
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../theme/app_theme.dart';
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
  late final Animation<double> _swapCurve;
  late final AnimationController _snapCtrl;
  late final Listenable _animListenable;

  List<PhotoItem> _visiblePhotos = const <PhotoItem>[];
  List<Widget> _cachedCardSlabs = const <Widget>[];
  bool? _cachedIsLight;
  double? _cachedScreenWidth;
  double? _cachedDpr;

  List<int> _order = <int>[];
  List<int> _prevOrder = <int>[];
  Offset _dragOffset = Offset.zero;
  Offset _releaseDragOffset = Offset.zero;
  Offset _snapStartOffset = Offset.zero;
  double _dragVelocityY = 0.0;
  bool _isDragging = false;

  @override
  void initState() {
    super.initState();
    _swapCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
      value: 1.0,
    );
    _swapCurve = CurvedAnimation(
      parent: _swapCtrl,
      curve: const Cubic(0.22, 1.0, 0.36, 1.0),
    );
    _snapCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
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
  }) {
    final bool needsRebuild = _cachedCardSlabs.length != _visiblePhotos.length ||
        _cachedIsLight != isLight ||
        _cachedScreenWidth != widget.screenWidth ||
        _cachedDpr != widget.devicePixelRatio;
    if (!needsRebuild) return;

    _cachedIsLight = isLight;
    _cachedScreenWidth = widget.screenWidth;
    _cachedDpr = widget.devicePixelRatio;
    _cachedCardSlabs = List<Widget>.generate(_visiblePhotos.length, (idx) {
      final photo = _visiblePhotos[idx];
      return RepaintBoundary(
        child: _SlabFrame(
          slabBg: slabBg,
          hairlineBorder: hairlineBorder,
          isFront: true,
          child: Image(
            image: PhotoImageProviders.forTier(
              photo.assetPath,
              tier: PhotoDecodeTier.editorialCard,
              logicalScreenWidth: widget.screenWidth * 0.35,
              devicePixelRatio: widget.devicePixelRatio,
            ),
            fit: BoxFit.cover,
            gaplessPlayback: true,
          ),
        ),
      );
    }, growable: false);
  }

  bool _samePhotoPrefix(List<PhotoItem> a, List<PhotoItem> b) {
    final lenA = math.min(a.length, _maxStackCards);
    final lenB = math.min(b.length, _maxStackCards);
    if (lenA != lenB) return false;
    for (int i = 0; i < lenA; i++) {
      if (a[i].id != b[i].id || a[i].assetPath != b[i].assetPath) {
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
    _prevOrder = List<int>.from(_order);
    _dragOffset = Offset.zero;
    _releaseDragOffset = Offset.zero;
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

  void _swap({Offset releaseOffset = Offset.zero}) {
    if (_visiblePhotos.length < 2) {
      widget.onSingleCardTap?.call();
      return;
    }
    if (_swapCtrl.isAnimating) return;

    _snapCtrl.stop();
    V3HapticsBridge.trigger('glass_switch');
    setState(() {
      _prevOrder = List<int>.from(_order);
      _order = <int>[..._order.sublist(1), _order.first];
      _releaseDragOffset = releaseOffset;
      _dragOffset = Offset.zero;
      _isDragging = false;
    });
    widget.onFrontPhotoChanged?.call(_order.first);

    if (MediaQuery.disableAnimationsOf(context)) {
      _swapCtrl.value = 1.0;
    } else {
      _swapCtrl.forward(from: 0.0);
    }
  }

  void _handleVerticalDragStart(DragStartDetails details) {
    if (_visiblePhotos.length < 2 || _swapCtrl.isAnimating) return;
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

  void _handleVerticalDragEnd(DragEndDetails details) {
    if (!_isDragging) return;
    final double vy = details.primaryVelocity ?? (_dragVelocityY * 45.0);
    final double dist = _dragOffset.dy.abs();
    if (dist >= 22.0 || vy.abs() >= 260.0) {
      _swap(releaseOffset: _dragOffset);
      return;
    }
    _isDragging = false;
    _snapStartOffset = _dragOffset;
    _snapCtrl.forward(from: 0.0);
  }

  void _handleVerticalDragCancel() {
    if (!_isDragging) return;
    _isDragging = false;
    _snapStartOffset = _dragOffset;
    _snapCtrl.forward(from: 0.0);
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
    final bool isLight = widget.theme.isLight;
    final Color slabBg = isLight
        ? const Color(0xFFFFFFFF)
        : const Color(0xFF23202A);
    final Color hairlineBorder = isLight
        ? const Color(0x1F1A171C)
        : const Color(0x28FFFFFF);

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
                final Offset liveDragOffset = _snapCtrl.isAnimating
                    ? Offset.lerp(
                        _snapStartOffset,
                        Offset.zero,
                        Curves.easeOutCubic.transform(_snapCtrl.value),
                      )!
                    : _dragOffset;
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
                  final int oldSlot = _prevOrder.indexOf(photoIdx);
                  final double fromSlot =
                      oldSlot >= 0 ? oldSlot.toDouble() : k.toDouble();
                  final double toSlot = k.toDouble();
                  final double animSlot =
                      lerpDouble(fromSlot, toSlot, t) ?? toSlot;

                  final bool isFrontNow = k == 0;
                  final bool wasFront = oldSlot == 0 && toSlot > 0;

                  Offset extraOffset = Offset.zero;
                  double extraRot = 0.0;
                  if (isFrontNow && (_isDragging || _snapCtrl.isAnimating)) {
                    extraOffset = liveDragOffset;
                    extraRot = liveDragOffset.dy * 0.0022;
                  } else if (wasFront && t < 1.0) {
                    extraOffset =
                        Offset.lerp(_releaseDragOffset, Offset.zero, t)!;
                    extraRot = extraOffset.dy * 0.0022 * (1.0 - t);
                  }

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
                          extraOffset: extraOffset,
                          extraRotateZ: extraRot,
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
    required this.isFront,
    required this.child,
  });

  final Color slabBg;
  final Color hairlineBorder;
  final bool isFront;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        color: slabBg,
        borderRadius: BorderRadius.circular(15.0),
        border: Border.all(color: hairlineBorder, width: 1.0),
        boxShadow: isFront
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
        borderRadius: BorderRadius.circular(12.5),
        child: child,
      ),
    );
  }
}
