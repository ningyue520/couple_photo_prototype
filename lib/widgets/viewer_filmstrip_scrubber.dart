import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/haptics_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';

/// V10.0 看图页底部实体胶片微缩导航条：
/// - 120Hz 同步联动主图 `PageController` 翻帧，零整页 rebuild；
/// - 当前选中帧平滑微微拓宽居中并带细线边框；
/// - 手指横向滑扫即可毫秒定位百张照片，轻点任意微缩帧平滑跳转；
/// - 跨帧触发 `crown_tick` 旗舰 X 轴表冠微震（兼容测试环境）；
/// - 纯净模式下丝滑淡出隐退；
/// - 内部仅使用标准 `Image` + `PhotoDecodeTier.microGrid`（动图锁首帧），绝不引入额外 `ExtendedImage`。
class ViewerFilmstripScrubber extends StatefulWidget {
  const ViewerFilmstripScrubber({
    super.key,
    required this.entries,
    required this.currentIndex,
    required this.theme,
    required this.visible,
    required this.onSelectIndex,
    this.pageListenable,
    this.pageReader,
    this.onScrubStateChanged,
    this.onPointerTouchChanged,
    this.onFrameTickHaptic,
    this.showForSinglePhoto = false,
    this.sharedThumbWidth,
  });

  final List<LibraryPhotoEntry> entries;
  final int currentIndex;
  final AdaptivePhotoTheme theme;
  final bool visible;

  /// 当用户滑扫（`immediate == true`）或点击微缩帧（`immediate == false`）时回调目标下标。
  final void Function(int index, {required bool immediate}) onSelectIndex;

  /// 主图 `PageController` 等滚动 Listenable，用于 120Hz 同步联动。
  final Listenable? pageListenable;

  /// 读取当前连续页码（例如 `() => _pageController.page ?? _currentIndex.toDouble()`）。
  final double Function()? pageReader;

  /// 滑扫开始/结束通知，供父页临时暂停实况播放或避免手势冲突。
  final ValueChanged<bool>? onScrubStateChanged;

  /// 指针落在/离开胶片条时的实时触摸状态通知，用于彻底屏蔽父页竖滑翻面/下拉误触发。
  final ValueChanged<bool>? onPointerTouchChanged;

  /// 跨帧触感回调（默认为 `V3HapticsBridge.trigger('crown_tick')`，可注入用于测试验证）。
  final ValueChanged<int>? onFrameTickHaptic;

  /// 默认仅在 2 张及以上照片时显示，保持单图极简纯粹。
  final bool showForSinglePhoto;

  /// 来源网格的离散像素桶宽（<= 480px 时直接复用主网格已解码缓存，避免重复解码与缓存冲刷）。
  final int? sharedThumbWidth;

  /// 单帧步进宽度（含微间距），供滑扫几何映射与测试校验。
  static const double baseItemWidth = 22.0;
  static const double activeItemWidth = 34.0;
  static const double itemGap = 3.5;
  static const double itemExtent = baseItemWidth + itemGap;
  static const double stripHeight = 36.0;

  @override
  State<ViewerFilmstripScrubber> createState() =>
      _ViewerFilmstripScrubberState();
}

class _ViewerFilmstripScrubberState extends State<ViewerFilmstripScrubber> {
  late final ScrollController _scrollController;
  late final _FilmstripFocusCoordinator _focusCoordinator;

  bool _isScrubbing = false;
  bool _isSyncingFromPage = false;
  int _syncAnimGen = 0;
  int _activeTouchPointers = 0;
  int _lastReportedIndex = -1;
  int _lastHapticMs = 0;

  @override
  void initState() {
    super.initState();
    _lastReportedIndex = widget.currentIndex;
    final double initialPage = widget.entries.isEmpty
        ? 0.0
        : widget.currentIndex
            .clamp(0, widget.entries.length - 1)
            .toDouble();
    _scrollController = ScrollController(
      initialScrollOffset: initialPage * ViewerFilmstripScrubber.itemExtent,
    );
    _focusCoordinator = _FilmstripFocusCoordinator(
      initialPage: widget.currentIndex.toDouble(),
    );
    widget.pageListenable?.addListener(_onPageListenableTick);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _jumpStripToPage(_readCurrentPage());
    });
  }

  @override
  void didUpdateWidget(covariant ViewerFilmstripScrubber oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pageListenable != widget.pageListenable) {
      oldWidget.pageListenable?.removeListener(_onPageListenableTick);
      widget.pageListenable?.addListener(_onPageListenableTick);
    }
    final bool nowHiddenByCount =
        widget.entries.isEmpty ||
        (!widget.showForSinglePhoto && widget.entries.length <= 1);
    if (nowHiddenByCount || (!widget.visible && oldWidget.visible)) {
      _resetInteractionState(notifyParent: true);
    }
    if (!_isScrubbing &&
        (oldWidget.currentIndex != widget.currentIndex ||
            oldWidget.entries.length != widget.entries.length)) {
      _lastReportedIndex = widget.currentIndex;
      final page = _readCurrentPage();
      _focusCoordinator.updatePage(page);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _isScrubbing) return;
        _jumpStripToPage(_readCurrentPage());
      });
    }
  }

  void _resetInteractionState({required bool notifyParent}) {
    _syncAnimGen++;
    _isSyncingFromPage = false;
    if (_isScrubbing) {
      _isScrubbing = false;
      if (notifyParent) {
        widget.onScrubStateChanged?.call(false);
      }
    }
    if (_activeTouchPointers > 0) {
      _activeTouchPointers = 0;
      if (notifyParent) {
        widget.onPointerTouchChanged?.call(false);
      }
    }
  }

  @override
  void dispose() {
    _resetInteractionState(notifyParent: true);
    widget.pageListenable?.removeListener(_onPageListenableTick);
    _scrollController.dispose();
    _focusCoordinator.dispose();
    super.dispose();
  }

  void _handlePointerDown(PointerDownEvent _) {
    final bool wasIdle = _activeTouchPointers == 0;
    _activeTouchPointers += 1;
    if (wasIdle) {
      widget.onPointerTouchChanged?.call(true);
    }
  }

  void _handlePointerUpOrCancel(PointerEvent _) {
    if (_activeTouchPointers <= 0) return;
    _activeTouchPointers = (_activeTouchPointers - 1).clamp(0, 10);
    if (_activeTouchPointers == 0) {
      widget.onPointerTouchChanged?.call(false);
    }
  }

  double _readCurrentPage() {
    if (widget.entries.isEmpty) return 0.0;
    final maxIdx = (widget.entries.length - 1).toDouble();
    final raw = widget.pageReader?.call() ?? widget.currentIndex.toDouble();
    if (!raw.isFinite) return widget.currentIndex.clamp(0, widget.entries.length - 1).toDouble();
    return raw.clamp(0.0, maxIdx);
  }

  void _onPageListenableTick() {
    if (!mounted || _isScrubbing || widget.entries.isEmpty) return;
    final page = _readCurrentPage();
    _focusCoordinator.updatePage(page);
    _jumpStripToPage(page);
  }

  void _jumpStripToPage(double page) {
    if (!_scrollController.hasClients ||
        !_scrollController.position.haveDimensions ||
        widget.entries.isEmpty) {
      return;
    }
    final double targetOffset = (page * ViewerFilmstripScrubber.itemExtent)
        .clamp(0.0, _scrollController.position.maxScrollExtent);
    if ((_scrollController.offset - targetOffset).abs() < 0.35) {
      return;
    }
    _syncAnimGen++;
    _isSyncingFromPage = true;
    try {
      _scrollController.jumpTo(targetOffset);
    } finally {
      _isSyncingFromPage = false;
    }
  }

  void _animateStripToOffset(double targetOffset, {required Duration duration}) {
    if (!_scrollController.hasClients ||
        !_scrollController.position.haveDimensions) {
      return;
    }
    final int animGen = ++_syncAnimGen;
    _isSyncingFromPage = true;
    _scrollController
        .animateTo(
          targetOffset,
          duration: duration,
          curve: AppMotion.switchCurve,
        )
        .whenComplete(() {
          if (animGen == _syncAnimGen) {
            _isSyncingFromPage = false;
          }
        });
  }

  void _emitCrownTick(int targetIndex) {
    if (widget.onFrameTickHaptic != null) {
      widget.onFrameTickHaptic!(targetIndex);
      return;
    }
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - _lastHapticMs < 24) return;
    _lastHapticMs = nowMs;
    HapticsService.instance.trigger(HapticCue.crownTick);
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (widget.entries.isEmpty) return false;

    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      // 用户主动拖拽时立即取消任何程序驱动动画令牌，防止 _isSyncingFromPage 吞掉滑扫。
      _syncAnimGen++;
      _isSyncingFromPage = false;
      if (!_isScrubbing) {
        _isScrubbing = true;
        widget.onScrubStateChanged?.call(true);
      }
      return false;
    }

    if (_isSyncingFromPage) return false;

    if (notification is ScrollUpdateNotification && _isScrubbing) {
      final double exactPage =
          (notification.metrics.pixels / ViewerFilmstripScrubber.itemExtent)
              .clamp(0.0, (widget.entries.length - 1).toDouble());
      _focusCoordinator.updatePage(exactPage);
      final int snappedIndex = exactPage.round().clamp(
        0,
        widget.entries.length - 1,
      );
      if (snappedIndex != _lastReportedIndex) {
        _lastReportedIndex = snappedIndex;
        _emitCrownTick(snappedIndex);
        widget.onSelectIndex(snappedIndex, immediate: true);
      }
    } else if (notification is ScrollEndNotification && _isScrubbing) {
      final double exactPage =
          (notification.metrics.pixels / ViewerFilmstripScrubber.itemExtent)
              .clamp(0.0, (widget.entries.length - 1).toDouble());
      final int settledIndex = exactPage.round().clamp(
        0,
        widget.entries.length - 1,
      );
      _focusCoordinator.updatePage(settledIndex.toDouble());
      _isScrubbing = false;
      widget.onScrubStateChanged?.call(false);
      if (settledIndex != _lastReportedIndex) {
        _lastReportedIndex = settledIndex;
        _emitCrownTick(settledIndex);
        widget.onSelectIndex(settledIndex, immediate: true);
      }
      // 柔和吸附至精确帧中心
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _isScrubbing) return;
        if (AppMotion.reduceMotionOf(context)) {
          _jumpStripToPage(settledIndex.toDouble());
          return;
        }
        if (_scrollController.hasClients &&
            _scrollController.position.haveDimensions) {
          final double snapOffset =
              (settledIndex * ViewerFilmstripScrubber.itemExtent).clamp(
                0.0,
                _scrollController.position.maxScrollExtent,
              );
          if ((_scrollController.offset - snapOffset).abs() > 0.5) {
            _animateStripToOffset(
              snapOffset,
              duration: const Duration(milliseconds: 140),
            );
          }
        }
      });
    }
    return false;
  }

  void _handleFrameTap(int index) {
    if (index < 0 || index >= widget.entries.length) return;
    if (index == _lastReportedIndex) return;
    _lastReportedIndex = index;
    _focusCoordinator.updatePage(index.toDouble());
    _emitCrownTick(index);
    widget.onSelectIndex(index, immediate: false);
    if (_scrollController.hasClients &&
        _scrollController.position.haveDimensions) {
      final double target = (index * ViewerFilmstripScrubber.itemExtent).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      if (AppMotion.reduceMotionOf(context)) {
        _jumpStripToPage(index.toDouble());
      } else {
        _animateStripToOffset(target, duration: AppMotion.quickSwitch);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.entries.isEmpty ||
        (!widget.showForSinglePhoto && widget.entries.length <= 1)) {
      return const SizedBox.shrink();
    }

    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final theme = widget.theme;

    return IgnorePointer(
      ignoring: !widget.visible,
      child: AnimatedSlide(
        offset: widget.visible ? Offset.zero : const Offset(0, 0.35),
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 200),
        curve: AppMotion.switchCurve,
        child: AnimatedOpacity(
          key: const Key('viewer_filmstrip_opacity'),
          opacity: widget.visible ? 1.0 : 0.0,
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 180),
          child: Semantics(
            label: '胶片微缩导航条，共 ${widget.entries.length} 张照片，当前第 ${widget.currentIndex + 1} 张',
            child: SizedBox(
              height: ViewerFilmstripScrubber.stripHeight,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final double viewportW = constraints.maxWidth.isFinite
                      ? constraints.maxWidth
                      : MediaQuery.sizeOf(context).width;
                  final double sidePad = math.max(
                    16.0,
                    (viewportW - ViewerFilmstripScrubber.itemExtent) * 0.5,
                  );

                  final Color edgeFadeColor = theme.canvasBase;
                  return Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: _handlePointerDown,
                    onPointerUp: _handlePointerUpOrCancel,
                    onPointerCancel: _handlePointerUpOrCancel,
                    child: NotificationListener<ScrollNotification>(
                      onNotification: _handleScrollNotification,
                      child: Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          ListView.builder(
                            key: const Key('viewer_filmstrip_list'),
                            controller: _scrollController,
                            scrollDirection: Axis.horizontal,
                            physics: const BouncingScrollPhysics(
                              parent: AlwaysScrollableScrollPhysics(),
                            ),
                            padding: EdgeInsets.symmetric(horizontal: sidePad),
                            itemExtent: ViewerFilmstripScrubber.itemExtent,
                            itemCount: widget.entries.length,
                            scrollCacheExtent: const ScrollCacheExtent.pixels(
                              ViewerFilmstripScrubber.itemExtent * 12,
                            ),
                            itemBuilder: (context, index) {
                              final photo = widget.entries[index].photo;
                              return _FilmstripFrameCell(
                                key: ValueKey<String>(
                                  'filmstrip_frame_${photo.id}',
                                ),
                                index: index,
                                totalCount: widget.entries.length,
                                isSelected: index == widget.currentIndex,
                                photo: photo,
                                theme: theme,
                                dpr: dpr,
                                sharedThumbWidth: widget.sharedThumbWidth,
                                proximityListenable:
                                    _focusCoordinator.listenableFor(index),
                                onTap: () => _handleFrameTap(index),
                              );
                            },
                          ),
                          Positioned(
                            left: 0,
                            top: 0,
                            bottom: 0,
                            width: 24,
                            child: IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.centerLeft,
                                    end: Alignment.centerRight,
                                    colors: <Color>[
                                      edgeFadeColor.withValues(alpha: 0.88),
                                      edgeFadeColor.withValues(alpha: 0.0),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            right: 0,
                            top: 0,
                            bottom: 0,
                            width: 24,
                            child: IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.centerLeft,
                                    end: Alignment.centerRight,
                                    colors: <Color>[
                                      edgeFadeColor.withValues(alpha: 0.0),
                                      edgeFadeColor.withValues(alpha: 0.88),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 仅向当前焦点 ±2 帧定向分发亲近度（0..1），彻底消除全条 50+ 格同步重建。
class _FilmstripFocusCoordinator {
  _FilmstripFocusCoordinator({required double initialPage})
    : _page = initialPage;

  final Map<int, _ScopedProximityNotifier> _notifiers =
      <int, _ScopedProximityNotifier>{};
  double _page;
  bool _disposed = false;

  double _proximityFor(int index, double page) {
    final double dist = (page - index).abs();
    if (dist >= 1.0) return 0.0;
    return (1.0 - dist).clamp(0.0, 1.0);
  }

  ValueListenable<double> listenableFor(int index) {
    final existing = _notifiers[index];
    if (existing != null) return existing;
    final notifier = _ScopedProximityNotifier(
      initialValue: _proximityFor(index, _page),
      onUnused: () => _prune(index),
    );
    if (!_disposed) {
      _notifiers[index] = notifier;
    }
    return notifier;
  }

  void _prune(int index) {
    if (_disposed) return;
    final n = _notifiers[index];
    if (n != null && !n.hasActiveListeners) {
      _notifiers.remove(index);
      n.dispose();
    }
  }

  void updatePage(double nextPage) {
    if (_disposed || (nextPage - _page).abs() <= 0.001) return;
    final double oldPage = _page;
    _page = nextPage;
    final int minIdx = math.min(oldPage.floor(), nextPage.floor()) - 2;
    final int maxIdx = math.max(oldPage.ceil(), nextPage.ceil()) + 2;
    for (int i = minIdx; i <= maxIdx; i++) {
      final notifier = _notifiers[i];
      if (notifier == null) continue;
      final double nextProx = _proximityFor(i, nextPage);
      if ((notifier.value - nextProx).abs() > 0.002) {
        notifier.setProximity(nextProx);
      }
    }
  }

  void dispose() {
    _disposed = true;
    final items = _notifiers.values.toList(growable: false);
    _notifiers.clear();
    for (final item in items) {
      item.dispose();
    }
  }
}

class _ScopedProximityNotifier extends ValueNotifier<double> {
  _ScopedProximityNotifier({
    required double initialValue,
    required this.onUnused,
  }) : super(initialValue);

  final VoidCallback onUnused;
  bool _disposed = false;

  bool get hasActiveListeners => !_disposed && hasListeners;

  void setProximity(double next) {
    if (_disposed) return;
    value = next;
  }

  @override
  void removeListener(VoidCallback listener) {
    if (_disposed) return;
    super.removeListener(listener);
    if (!hasListeners) {
      onUnused();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    super.dispose();
  }
}

class _FilmstripFrameCell extends StatelessWidget {
  const _FilmstripFrameCell({
    super.key,
    required this.index,
    required this.totalCount,
    required this.isSelected,
    required this.photo,
    required this.theme,
    required this.dpr,
    this.sharedThumbWidth,
    required this.proximityListenable,
    required this.onTap,
  });

  static const double _fixedFrameWidth = 22.0;
  static const double _fixedFrameHeight = 30.0;

  final int index;
  final int totalCount;
  final bool isSelected;
  final PhotoItem photo;
  final AdaptivePhotoTheme theme;
  final double dpr;
  final int? sharedThumbWidth;
  final ValueListenable<double> proximityListenable;
  final VoidCallback onTap;

  Widget _buildThumbImage() {
    final int? sharedW = sharedThumbWidth;
    final ImageProvider provider = sharedW != null
        ? PhotoImageProviders.stillForExactGridWidth(
            photo.assetPath,
            width: sharedW,
            isAnimated: photo.isAnimatedImage,
            sha256: photo.sha256,
          )
        : PhotoImageProviders.stillForTier(
            photo.assetPath,
            tier: PhotoDecodeTier.microGrid,
            logicalScreenWidth: 160,
            devicePixelRatio: dpr,
            isAnimated: photo.isAnimatedImage,
            sha256: photo.sha256,
          );

    return photo.isAnimatedImage
        ? _SafeFirstFrameThumb(
            provider: provider,
            theme: theme,
          )
        : Image(
            image: provider,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            filterQuality: FilterQuality.low,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => ColoredBox(
              color: theme.surfaceSecondary,
              child: Icon(
                Icons.photo_outlined,
                size: 12,
                color: theme.textSecondary.withValues(alpha: 0.45),
              ),
            ),
          );
  }

  @override
  Widget build(BuildContext context) {
    final bool isSyncBlob =
        PhotoImageProviders.extractSyncBlobKey(photo.assetPath) != null;
    final Widget thumbImage = isSyncBlob
        ? ValueListenableBuilder<int>(
            valueListenable: PhotoImageProviders.syncBlobRevision,
            builder: (context, _, _) => _buildThumbImage(),
          )
        : _buildThumbImage();

    final Color inactiveVeilColor = theme.isLight
        ? theme.canvasBase
        : Colors.black;

    final String trimmedCaption = photo.caption.trim();
    final String frameSemanticLabel = trimmedCaption.isNotEmpty
        ? '第 ${index + 1} 张，共 $totalCount 张，$trimmedCaption'
        : '第 ${index + 1} 张，共 $totalCount 张';

    return Semantics(
      button: true,
      selected: isSelected,
      excludeSemantics: true,
      label: frameSemanticLabel,
      onTap: onTap,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Center(
          child: ValueListenableBuilder<double>(
            valueListenable: proximityListenable,
            child: thumbImage,
            builder: (context, proximity, child) {
              final double eased = Curves.easeOutCubic.transform(
                proximity.clamp(0.0, 1.0),
              );
              // 固定外框 + 等比微缩（0.86 -> 1.00），去除 16% 横向拉胖防变形与撞邻帧，每帧 0 layout
              final double uniformScale = 0.86 + 0.14 * eased;
              final double dimAlpha =
                  (1.0 - eased) * (theme.isLight ? 0.22 : 0.30);

              return Transform.scale(
                scale: uniformScale,
                child: SizedBox(
                  width: _fixedFrameWidth,
                  height: _fixedFrameHeight,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(5.5),
                      color: theme.surfaceSecondary,
                      border: Border.all(
                        color: eased > 0.35
                            ? theme.accent
                            : theme.cardBorderColor.withValues(alpha: 0.78),
                        width: eased > 0.35 ? 1.4 : 0.6,
                      ),
                      boxShadow: eased > 0.45
                          ? <BoxShadow>[
                              BoxShadow(
                                color: theme.subtleShadowColor,
                                blurRadius: 6.0,
                                offset: const Offset(0, 2),
                              ),
                            ]
                          : null,
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(5.0),
                      child: Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          child!,
                          if (dimAlpha > 0.01)
                            IgnorePointer(
                              child: ColoredBox(
                                color: inactiveVeilColor.withValues(
                                  alpha: dimAlpha,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 动图首帧缩略图安全容器：
/// 通过 `ImageStreamCompleterHandle` 保护异步单帧解码流直至完成或出错后再释放，
/// 彻底防止高速翻页或页面提前卸载时 `FirstFrameImageProvider` 抛出 `Stream has been disposed`。
class _SafeFirstFrameThumb extends StatefulWidget {
  const _SafeFirstFrameThumb({
    required this.provider,
    required this.theme,
  });

  final ImageProvider provider;
  final AdaptivePhotoTheme theme;

  @override
  State<_SafeFirstFrameThumb> createState() => _SafeFirstFrameThumbState();
}

class _SafeFirstFrameThumbState extends State<_SafeFirstFrameThumb> {
  ImageStream? _stream;
  ImageStreamListener? _listener;
  ImageStreamCompleterHandle? _keepAliveHandle;
  ImageInfo? _imageInfo;
  bool _failed = false;
  bool _resolvingStream = false;
  int _resolveGen = 0;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant _SafeFirstFrameThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.provider != widget.provider) {
      _detach();
      _failed = false;
      _resolve();
    }
  }

  void _releaseKeepAlive() {
    _keepAliveHandle?.dispose();
    _keepAliveHandle = null;
  }

  void _safeMarkFailed(int gen) {
    if (!mounted || gen != _resolveGen) return;
    if (_resolvingStream) {
      _failed = true;
      return;
    }
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || gen != _resolveGen) return;
        setState(() {
          _failed = true;
        });
      });
    } else {
      setState(() {
        _failed = true;
      });
    }
  }

  void _resolve() {
    final int gen = ++_resolveGen;
    final stream = widget.provider.resolve(ImageConfiguration.empty);
    _stream = stream;
    bool settled = false;

    void finishKeepAlive() {
      if (settled) return;
      settled = true;
      if (gen == _resolveGen) {
        _releaseKeepAlive();
      }
    }

    final listener = ImageStreamListener(
      (ImageInfo info, bool synchronousCall) {
        finishKeepAlive();
        if (!mounted || gen != _resolveGen) return;
        final cloned = info.clone();
        if (synchronousCall || _resolvingStream) {
          _imageInfo?.dispose();
          _imageInfo = cloned;
          _failed = false;
        } else {
          setState(() {
            _imageInfo?.dispose();
            _imageInfo = cloned;
            _failed = false;
          });
        }
      },
      onError: (_, _) {
        finishKeepAlive();
        _safeMarkFailed(gen);
      },
    );
    _listener = listener;
    _resolvingStream = true;
    try {
      _keepAliveHandle = stream.completer?.keepAlive();
      stream.addListener(listener);
    } finally {
      _resolvingStream = false;
    }
    if (settled) {
      _releaseKeepAlive();
    }
  }

  void _detach() {
    _resolveGen++;
    if (_stream != null && _listener != null) {
      _stream!.removeListener(_listener!);
    }
    _stream = null;
    _listener = null;
    _releaseKeepAlive();
  }

  @override
  void dispose() {
    _detach();
    _imageInfo?.dispose();
    _imageInfo = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final info = _imageInfo;
    if (info != null) {
      return RawImage(
        image: info.image,
        scale: info.scale,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.low,
      );
    }
    if (_failed) {
      return ColoredBox(
        color: widget.theme.surfaceSecondary,
        child: Icon(
          Icons.photo_outlined,
          size: 12,
          color: widget.theme.textSecondary.withValues(alpha: 0.45),
        ),
      );
    }
    return ColoredBox(color: widget.theme.surfaceSecondary);
  }
}
