import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:extended_image/extended_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/sound_service.dart';
import '../services/tilt_sensor_service.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';
import '../widgets/album_action_sheets.dart' show performAlbumDeletion;
import '../widgets/glass_toast.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/photo_zoom_route.dart';
import '../widgets/postcard_export_sheet.dart';
import '../widgets/silk_shader_canvas.dart';
import '../widgets/sparkle_burst_overlay.dart';
import '../widgets/spring_pressable.dart';

/// 页面二：全屏看图页（V4 零重影单图层转场 × 随手多维返回 × 真·随图自适应明暗配色 × 3D 翻面水晶明信片）。
class PhotoViewerPage extends StatefulWidget {
  const PhotoViewerPage({
    super.key,
    required this.entries,
    required this.initialIndex,
    required this.interactionStore,
    required this.libraryStore,
    required this.thumbnailProviders,
    this.zoomHandle,
    this.hideViewerPhotoNotifier,
    this.hiddenSourcePhotoIdNotifier,
    this.onRequestEditPhoto,
    this.onRequestMovePhoto,
  });

  final List<LibraryPhotoEntry> entries;
  final int initialIndex;
  final MemoryInteractionStore interactionStore;
  final AlbumLibraryStore libraryStore;
  final Map<String, ImageProvider> thumbnailProviders;
  final PhotoZoomHandle? zoomHandle;
  final ValueListenable<bool>? hideViewerPhotoNotifier;
  final ValueNotifier<String?>? hiddenSourcePhotoIdNotifier;
  final Future<void> Function(BuildContext context, LibraryPhotoEntry entry)?
  onRequestEditPhoto;
  final Future<void> Function(BuildContext context, LibraryPhotoEntry entry)?
  onRequestMovePhoto;

  @override
  State<PhotoViewerPage> createState() => _PhotoViewerPageState();
}

class _PhotoViewerPageState extends State<PhotoViewerPage>
    with TickerProviderStateMixin {
  static final ValueNotifier<bool> _neverHideFallback = ValueNotifier<bool>(false);
  late final ExtendedPageController _pageController;
  final Map<int, GlobalKey<ExtendedImageGestureState>> _gestureKeys =
      <int, GlobalKey<ExtendedImageGestureState>>{};
  final Map<String, double> _resolvedAspects = <String, double>{};

  late final AnimationController _flipController;
  late final AnimationController _peekController;
  late final AnimationController _pullResetController;
  final ScrollController _whisperScrollController = ScrollController();
  final SparkleBurstController _sparkleController = SparkleBurstController();
  final GlobalKey _heartButtonKey = GlobalKey();
  final TextEditingController _whisperController = TextEditingController();

  Timer? _flipPeekTimer;
  Offset? _doubleTapGlobalPos;

  late int _currentIndex;
  bool _showOverlay = true;
  bool _isPopping = false;
  bool _isFlipped = false;
  late String _activeAuthor;

  // 单指向下跟手拉回 / 向上 3D 掀卡翻面 / 背面下拉翻回指针状态
  int _activePointers = 0;
  int? _trackingPointer;
  Offset? _pointerStartPos;
  Offset? _lastPointerPos;
  int _lastPointerTimeMs = 0;
  double _pointerVelocityY = 0.0;
  bool _isDraggingFlipUp = false;
  bool _isDraggingFlipDown = false;
  bool _isPullingDown = false;
  bool _magneticSnapFired = false;
  Offset _pullOffset = Offset.zero;
  double _pullScale = 1.0;

  // 双指捏合退出追踪
  bool _pinchStartedUnzoomed = false;
  double _pinchMinScaleReached = 1.0;

  // 仙女棒星轨节流记数状态
  Offset? _lastWandHeartPos;
  int _lastWandHeartMs = 0;

  List<LibraryPhotoEntry> get _liveEntries {
    // 跟随仓库同步最新元数据与删除变化
    final List<LibraryPhotoEntry> synced = <LibraryPhotoEntry>[];
    for (final entry in widget.entries) {
      final latestAlbum = widget.libraryStore.albumById(entry.album.albumId);
      if (latestAlbum == null) continue;
      final idx = latestAlbum.photos.indexWhere((p) => p.id == entry.photo.id);
      if (idx >= 0) {
        synced.add(
          LibraryPhotoEntry(album: latestAlbum, photo: latestAlbum.photos[idx]),
        );
      }
    }
    return synced;
  }

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex.clamp(
      0,
      math.max(0, widget.entries.length - 1),
    );
    _pageController = ExtendedPageController(initialPage: _currentIndex);
    _activeAuthor = _extractFirstAuthor(widget.libraryStore.coupleLabel);

    _flipController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 460),
    );
    _peekController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 480),
    );
    _pullResetController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    );

    TiltSensorService.instance.attach();
    _enterImmersiveMode();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncZoomHandle(_currentIndex);
      _precacheNeighbors(_currentIndex);
      _scheduleFlipPeekIfNeeded();
    });
  }

  @override
  void dispose() {
    _flipPeekTimer?.cancel();
    TiltSensorService.instance.detach();
    _restoreSystemUi();
    _flipController.dispose();
    _peekController.dispose();
    _pullResetController.dispose();
    _whisperScrollController.dispose();
    _sparkleController.dispose();
    _whisperController.dispose();
    _pageController.dispose();
    clearGestureDetailsCache();
    super.dispose();
  }

  List<String> _authorOptions() {
    final parts = widget.libraryStore.coupleLabel
        .split('&')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (parts.length >= 2) {
      return <String>[parts[0], parts[1]];
    }
    return const <String>['小满', '阿泽'];
  }

  String _extractFirstAuthor(String coupleLabel) {
    final opts = _authorOptions();
    return opts.first;
  }

  void _scheduleFlipPeekIfNeeded() {
    if (widget.interactionStore.hasDiscoveredFlip ||
        MediaQuery.disableAnimationsOf(context)) {
      return;
    }
    _flipPeekTimer = Timer(const Duration(milliseconds: 900), () async {
      if (!mounted ||
          _isFlipped ||
          _isPopping ||
          _isDraggingFlipUp ||
          _isDraggingFlipDown ||
          _isPullingDown ||
          widget.interactionStore.hasDiscoveredFlip) {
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
      // 测试环境忽略
    }
  }

  void _restoreSystemUi() {
    try {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } catch (_) {
      // 忽略异常
    }
  }

  void _syncZoomHandle(int index) {
    final entries = _liveEntries;
    if (entries.isEmpty || index < 0 || index >= entries.length) return;
    final photo = entries[index].photo;
    final media = MediaQuery.of(context);
    final provider = PhotoImageProviders.fullScreen(
      photo.assetPath,
      logicalScreenWidth: media.size.width,
      devicePixelRatio: media.devicePixelRatio,
    );
    if (widget.zoomHandle != null) {
      widget.zoomHandle!.activePhoto = photo;
      widget.zoomHandle!.activeProvider = provider;
      widget.zoomHandle!.activeAspectRatio = _resolvedAspects[photo.id];
    }
    _resolvePhotoAspect(photo, provider);
  }

  void _resolvePhotoAspect(PhotoItem photo, ImageProvider provider) {
    if (_resolvedAspects.containsKey(photo.id)) return;
    final stream = provider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (ImageInfo info, bool sync) {
        stream.removeListener(listener);
        final ui.Image img = info.image;
        if (img.width > 0 && img.height > 0 && mounted) {
          final ratio = img.width / img.height;
          _resolvedAspects[photo.id] = ratio;
          if (widget.zoomHandle?.activePhoto.id == photo.id) {
            widget.zoomHandle!.activeAspectRatio = ratio;
          }
        }
      },
      onError: (_, _) {
        stream.removeListener(listener);
      },
    );
    stream.addListener(listener);
  }

  void _precacheNeighbors(int index) {
    final media = MediaQuery.of(context);
    final entries = _liveEntries;
    for (final offset in const <int>[-1, 1]) {
      final neighborIndex = index + offset;
      if (neighborIndex < 0 || neighborIndex >= entries.length) {
        continue;
      }
      final photo = entries[neighborIndex].photo;
      final provider = PhotoImageProviders.fullScreen(
        photo.assetPath,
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

  Rect _currentDisplayImageRect(PhotoItem photo) {
    final size = MediaQuery.sizeOf(context);
    final baseRect = PhotoZoomRoute.computeContainedPhotoRect(
      screenSize: size,
      photo: photo,
      aspectOverride: _resolvedAspects[photo.id],
    );
    if (!_isPullingDown && _pullOffset == Offset.zero && _pullScale == 1.0) {
      return baseRect;
    }
    final center = baseRect.center + _pullOffset;
    return Rect.fromCenter(
      center: center,
      width: baseRect.width * _pullScale,
      height: baseRect.height * _pullScale,
    );
  }

  void _handleDoubleTapHeartAt(Offset origin, PhotoItem photo) {
    if (_isFlipped || _isPopping) return;
    V3HapticsBridge.trigger('magnetic_snap');
    SoundService.instance.playSfx(AppSoundEffect.sparkle);
    widget.interactionStore.addHearts(photo.id);
    final theme = AdaptivePhotoTheme.fromPhoto(
      photo,
      atmosphere: widget.libraryStore.themeAtmosphere,
    );
    _sparkleController.burstHeartAt(
      origin,
      heartColor: theme.accent,
    );
  }

  void _snapFlipTo(bool flipToBack) {
    if (flipToBack) {
      widget.interactionStore.markFlipDiscovered();
    }
    V3HapticsBridge.trigger(flipToBack ? 'magnetic_snap' : 'glass_switch');
    SoundService.instance.playSfx(AppSoundEffect.shutter);
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _isFlipped = flipToBack;
      _isDraggingFlipDown = false;
      if (_isFlipped) {
        _showOverlay = true;
      }
    });
    if (MediaQuery.disableAnimationsOf(context)) {
      _flipController.value = flipToBack ? 1.0 : 0.0;
    } else if (flipToBack) {
      _flipController.animateTo(
        1.0,
        duration: const Duration(milliseconds: 340),
        curve: Curves.easeOutBack,
      );
    } else {
      _flipController.animateTo(
        0.0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _onPointerDown(PointerDownEvent event) {
    _activePointers += 1;
    if (_activePointers == 1 && !_isFlipped && !_isPopping) {
      _pullResetController.stop();
      _trackingPointer = event.pointer;
      _pointerStartPos = event.position;
      _lastPointerPos = event.position;
      _lastPointerTimeMs = event.timeStamp.inMilliseconds;
      _pointerVelocityY = 0.0;
      _isDraggingFlipUp = false;
      _isDraggingFlipDown = false;
      _isPullingDown = false;
      _magneticSnapFired = false;
      _pinchStartedUnzoomed = false;
      _pinchMinScaleReached = 1.0;
    } else if (_activePointers == 1 && _isFlipped && !_isPopping) {
      _trackingPointer = event.pointer;
      _pointerStartPos = event.position;
      _lastPointerPos = event.position;
      _lastPointerTimeMs = event.timeStamp.inMilliseconds;
      _pointerVelocityY = 0.0;
      _isDraggingFlipUp = false;
      _isDraggingFlipDown = false;
      _isPullingDown = false;
      _magneticSnapFired = false;
    } else if (_activePointers == 2 && !_isFlipped && !_isPopping) {
      _trackingPointer = null;
      _isDraggingFlipUp = false;
      _isDraggingFlipDown = false;
      _isPullingDown = false;
      _pinchStartedUnzoomed = _currentImageScale() <= 1.04;
      _pinchMinScaleReached = _currentImageScale();
    } else {
      _trackingPointer = null;
      _isDraggingFlipUp = false;
      _isDraggingFlipDown = false;
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_isFlipped) {
      if (_activePointers != 1 ||
          event.pointer != _trackingPointer ||
          _pointerStartPos == null ||
          _isPopping) {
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
      if (!_isDraggingFlipDown) {
        final bool listAtTop = !_whisperScrollController.hasClients ||
            _whisperScrollController.offset <= 2.0;
        if (totalDelta.dy > 12.0 &&
            totalDelta.dy.abs() > totalDelta.dx.abs() * 1.15 &&
            listAtTop) {
          FocusManager.instance.primaryFocus?.unfocus();
          setState(() => _isDraggingFlipDown = true);
        } else {
          return;
        }
      }

      final screenH = MediaQuery.sizeOf(context).height.clamp(420.0, 1400.0);
      final pullProgress =
          ((totalDelta.dy - 12.0) / (screenH * 0.38)).clamp(0.0, 1.0);
      _flipController.value = (1.0 - pullProgress).clamp(0.0, 1.0);
      if (!_magneticSnapFired && _flipController.value <= 0.58) {
        _magneticSnapFired = true;
        V3HapticsBridge.trigger('magnetic_snap');
      }
      return;
    }

    if (_activePointers >= 2 && _pinchStartedUnzoomed && !_isPopping) {
      final scaleNow = _currentImageScale();
      if (scaleNow < _pinchMinScaleReached) {
        _pinchMinScaleReached = scaleNow;
      }
      return;
    }

    if (_activePointers != 1 ||
        event.pointer != _trackingPointer ||
        _pointerStartPos == null ||
        _isPopping ||
        _sparkleController.isWandActive ||
        _currentImageScale() > 1.04) {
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

    // 1. 下拉跟手缩回返回判定
    if (_isPullingDown) {
      final screenH = MediaQuery.sizeOf(context).height.clamp(420.0, 1400.0);
      final clampedDy = totalDelta.dy.clamp(0.0, screenH * 0.75);
      final nextScale = (1.0 - clampedDy / (screenH * 1.35)).clamp(0.66, 1.0);
      setState(() {
        _pullOffset = Offset(totalDelta.dx * 0.45, clampedDy);
        _pullScale = nextScale;
      });
      return;
    }

    // 2. 上推 3D 掀卡翻面判定
    if (_isDraggingFlipUp) {
      final screenH = MediaQuery.sizeOf(context).height.clamp(420.0, 1400.0);
      final v = ((-totalDelta.dy - 12.0) / (screenH * 0.38)).clamp(0.0, 1.0);
      _flipController.value = v;
      if (!_magneticSnapFired && v >= 0.42) {
        _magneticSnapFired = true;
        V3HapticsBridge.trigger('magnetic_snap');
      }
      return;
    }

    // 初次进入单向手势分流（低门槛竖向分流，横划依然留给左右切页）
    if (totalDelta.dy.abs() > 10.0 &&
        totalDelta.dy.abs() > totalDelta.dx.abs() * 1.15) {
      if (totalDelta.dy > 0) {
        final entries = _liveEntries;
        if (entries.isNotEmpty && _currentIndex < entries.length) {
          widget.hiddenSourcePhotoIdNotifier?.value =
              entries[_currentIndex].photo.id;
        }
        setState(() {
          _isPullingDown = true;
        });
      } else {
        setState(() {
          _isDraggingFlipUp = true;
        });
      }
    }
  }

  void _onPointerUpOrCancel(int pointerId) {
    _activePointers = (_activePointers - 1).clamp(0, 10);

    // 双指捏合缩小退出判定
    if (_activePointers == 0 && _pinchStartedUnzoomed) {
      final minReached = _pinchMinScaleReached;
      _pinchStartedUnzoomed = false;
      _pinchMinScaleReached = 1.0;
      if (minReached < 0.88 && !_isFlipped && !_isPopping) {
        _exitViewerWithCurrentRect();
        return;
      }
    }

    if (pointerId != _trackingPointer) {
      return;
    }
    _trackingPointer = null;

    if (_isDraggingFlipDown) {
      final bool shouldFlipToFront =
          _flipController.value <= 0.58 || _pointerVelocityY > 400.0;
      setState(() => _isDraggingFlipDown = false);
      _snapFlipTo(!shouldFlipToFront);
      return;
    }

    if (_isPullingDown) {
      final bool shouldDismiss =
          _pullOffset.dy > 58.0 || _pointerVelocityY > 360.0;
      if (shouldDismiss) {
        _exitViewerWithCurrentRect();
      } else {
        _springBackPull();
      }
      return;
    }

    if (_isDraggingFlipUp) {
      final bool shouldSnapToBack =
          _flipController.value >= 0.42 || _pointerVelocityY < -400.0;
      setState(() {
        _isDraggingFlipUp = false;
      });
      _snapFlipTo(shouldSnapToBack);
    }
  }

  void _springBackPull() {
    final startOffset = _pullOffset;
    final startScale = _pullScale;
    setState(() {
      _isPullingDown = false;
    });
    _pullResetController.stop();
    _pullResetController.reset();

    void listener() {
      final t = Curves.easeOutCubic.transform(_pullResetController.value);
      if (!mounted) return;
      setState(() {
        _pullOffset = Offset.lerp(startOffset, Offset.zero, t)!;
        _pullScale = startScale + (1.0 - startScale) * t;
      });
    }

    _pullResetController.addListener(listener);
    _pullResetController.forward().whenComplete(() {
      _pullResetController.removeListener(listener);
      if (mounted && !_isPopping) {
        widget.hiddenSourcePhotoIdNotifier?.value = null;
      }
    });
  }

  void _handleSurfaceTapUp(TapUpDetails details, PhotoItem currentPhoto) {
    if (_isFlipped ||
        _isPullingDown ||
        _isDraggingFlipUp ||
        _isDraggingFlipDown ||
        _isPopping) {
      return;
    }
    if (_currentImageScale() > 1.04) {
      setState(() => _showOverlay = !_showOverlay);
      return;
    }
    final imageRect = _currentDisplayImageRect(currentPhoto);
    if (!imageRect.contains(details.globalPosition)) {
      // 轻点照片外上下空白区直接返回
      _exitViewerWithCurrentRect();
    } else {
      // 轻点照片本体切换纯净无字看图
      setState(() => _showOverlay = !_showOverlay);
    }
  }

  void _exitViewerWithCurrentRect() {
    if (_isFlipped) {
      _snapFlipTo(false);
      return;
    }
    if (_isPopping) return;

    final entries = _liveEntries;
    if (entries.isNotEmpty && _currentIndex < entries.length) {
      final activePhoto = entries[_currentIndex].photo;
      _syncZoomHandle(_currentIndex);
      if (widget.zoomHandle != null) {
        widget.zoomHandle!.departureVisualRect =
            _currentDisplayImageRect(activePhoto);
      }
      widget.hiddenSourcePhotoIdNotifier?.value = activePhoto.id;
    }

    setState(() {
      _isPopping = true;
      _isPullingDown = false;
    });
    Navigator.of(context).pop();
  }

  void _triggerHeartSparkle(PhotoItem photo, {Offset? origin}) {
    V3HapticsBridge.trigger('light_tap');
    SoundService.instance.playSfx(AppSoundEffect.sparkle);
    widget.interactionStore.addHearts(photo.id);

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
    if (_isFlipped || _isDraggingFlipUp || _isPullingDown) return;
    final entries = _liveEntries;
    if (_currentIndex >= entries.length) return;
    final currentPhoto = entries[_currentIndex].photo;
    _lastWandHeartPos = details.globalPosition;
    _lastWandHeartMs = DateTime.now().millisecondsSinceEpoch;
    _sparkleController.startWandAt(details.globalPosition);
    V3HapticsBridge.trigger('sparkle_charge');
    SoundService.instance.playSfx(AppSoundEffect.sparkle);
    widget.interactionStore.addHearts(currentPhoto.id);
  }

  void _handleWandMove(LongPressMoveUpdateDetails details) {
    if (!_sparkleController.isWandActive) return;
    final entries = _liveEntries;
    if (_currentIndex >= entries.length) return;
    _sparkleController.moveWandTo(details.globalPosition);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final movedDist = _lastWandHeartPos == null
        ? 999.0
        : (details.globalPosition - _lastWandHeartPos!).distance;
    if (movedDist >= 28.0 && nowMs - _lastWandHeartMs >= 160) {
      _lastWandHeartPos = details.globalPosition;
      _lastWandHeartMs = nowMs;
      V3HapticsBridge.trigger('sparkle_charge');
      widget.interactionStore.addHearts(entries[_currentIndex].photo.id);
    }
  }

  void _handleWandEnd() {
    if (_sparkleController.isWandActive) {
      _sparkleController.endWand();
    }
    _lastWandHeartPos = null;
  }

  void _submitWhisper(PhotoItem currentPhoto) {
    final text = _whisperController.text.trim();
    if (text.isEmpty) return;
    V3HapticsBridge.trigger('light_tap');
    SoundService.instance.playSfx(AppSoundEffect.sparkle);
    widget.interactionStore.addWhisper(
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

  Future<void> _openMoreActions(LibraryPhotoEntry entry, AdaptivePhotoTheme theme) async {
    V3HapticsBridge.trigger('light_tap');
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: LiquidGlassContainer(
              theme: theme,
              fillColor: theme.glassFillElevated,
              borderRadius: 24,
              blurSigma: 12,
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  _SheetActionTile(
                    icon: Icons.auto_awesome_mosaic_outlined,
                    label: '生成明信片分享',
                    theme: theme,
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      showPostcardExportSheet(
                        context,
                        entry: entry,
                        libraryStore: widget.libraryStore,
                        interactionStore: widget.interactionStore,
                        theme: theme,
                      );
                    },
                  ),
                  _SheetActionTile(
                    icon: Icons.edit_note_rounded,
                    label: '编辑心情短句与地点',
                    theme: theme,
                    onTap: () async {
                      Navigator.of(sheetContext).pop();
                      if (widget.onRequestEditPhoto != null) {
                        await widget.onRequestEditPhoto!(context, entry);
                      }
                    },
                  ),
                  _SheetActionTile(
                    icon: Icons.photo_album_outlined,
                    label: '设为「${entry.album.title}」封面',
                    theme: theme,
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      widget.libraryStore.setAlbumCover(
                        albumId: entry.album.albumId,
                        photoId: entry.photo.id,
                      );
                      V3HapticsBridge.trigger('glass_switch');
                      GlassToast.show(
                        context,
                        '已设为「${entry.album.title}」封面',
                        theme: theme,
                        icon: Icons.check_circle_outline_rounded,
                      );
                    },
                  ),
                  if (widget.onRequestMovePhoto != null)
                    _SheetActionTile(
                      icon: Icons.drive_file_move_outlined,
                      label: '移动到其他相册',
                      theme: theme,
                      onTap: () async {
                        Navigator.of(sheetContext).pop();
                        await widget.onRequestMovePhoto!(context, entry);
                      },
                    ),
                  _SheetActionTile(
                    icon: Icons.delete_outline_rounded,
                    label: '删除这张照片',
                    theme: theme,
                    isDestructive: true,
                    onTap: () async {
                      Navigator.of(sheetContext).pop();
                      final remainingCount = _liveEntries.length - 1;
                      final removed = await performAlbumDeletion(
                        context,
                        widget.libraryStore,
                        () => widget.libraryStore.deletePhotos(
                          albumId: entry.album.albumId,
                          photoIds: <String>[entry.photo.id],
                        ),
                      );
                      if (!removed || !mounted) return;
                      if (remainingCount <= 0) {
                        Navigator.of(context).pop();
                      } else {
                        setState(() {
                          _currentIndex =
                              _currentIndex.clamp(0, remainingCount - 1);
                        });
                        _syncZoomHandle(_currentIndex);
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final reduceMotion = media.disableAnimations;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _exitViewerWithCurrentRect();
        }
      },
      child: ListenableBuilder(
        listenable: Listenable.merge(<Listenable>[
          widget.interactionStore,
          widget.libraryStore,
        ]),
        builder: (context, _) {
          final entries = _liveEntries;
          if (entries.isEmpty) {
            return const SizedBox.shrink();
          }
          final safeIdx = _currentIndex.clamp(0, entries.length - 1);
          final currentEntry = entries[safeIdx];
          final currentPhoto = currentEntry.photo;
          final whispers = widget.interactionStore.whispersFor(currentPhoto);
          final bool overlayVisible =
              (_showOverlay &&
                  !_isPullingDown &&
                  !_isPopping &&
                  !_isDraggingFlipUp &&
                  !_isDraggingFlipDown) ||
              (_isFlipped && !_isDraggingFlipDown);
          final String indexText =
              '${(safeIdx + 1).toString().padLeft(2, '0')} / ${entries.length.toString().padLeft(2, '0')}';

          final double pullFade = _isPullingDown
              ? (1.0 - _pullOffset.dy / (media.size.height * 0.45)).clamp(
                  0.0,
                  1.0,
                )
              : 1.0;

          final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromPhoto(
            currentPhoto,
            atmosphere: widget.libraryStore.themeAtmosphere,
          );

          return Stack(
            fit: StackFit.expand,
            children: <Widget>[
              // 自适应流光背景（独立底层隔离 + 随滑图实时插值，零前景整页重建）
              Positioned.fill(
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: _pageController,
                    builder: (context, _) {
                      final double livePage = (_pageController.hasClients &&
                              _pageController.position.haveDimensions)
                          ? (_pageController.page ?? safeIdx.toDouble())
                          : safeIdx.toDouble();
                      final int firstIdx =
                          livePage.floor().clamp(0, entries.length - 1);
                      final int nextIdx =
                          livePage.ceil().clamp(0, entries.length - 1);
                      final double frac = (livePage - firstIdx).clamp(0.0, 1.0);
                      final AdaptivePhotoTheme liveBgTheme =
                          AdaptivePhotoTheme.lerp(
                            AdaptivePhotoTheme.fromPhoto(
                              entries[firstIdx].photo,
                              atmosphere: widget.libraryStore.themeAtmosphere,
                            ),
                            AdaptivePhotoTheme.fromPhoto(
                              entries[nextIdx].photo,
                              atmosphere: widget.libraryStore.themeAtmosphere,
                            ),
                            frac,
                          );
                      final canvas = SilkShaderCanvas(
                        theme: liveBgTheme,
                        animate: false,
                        tiltListenable: TiltSensorService.instance.tilt,
                        tyndallIntensity: _isFlipped ? 0.56 : 0.42,
                      );
                      if (!_isPullingDown) {
                        return canvas;
                      }
                      return Opacity(opacity: pullFade, child: canvas);
                    },
                  ),
                ),
              ),

                  Listener(
                    onPointerDown: _onPointerDown,
                    onPointerMove: _onPointerMove,
                    onPointerUp: (e) => _onPointerUpOrCancel(e.pointer),
                    onPointerCancel: (e) => _onPointerUpOrCancel(e.pointer),
                    child: Scaffold(
                      backgroundColor: Colors.transparent,
                      resizeToAvoidBottomInset: true,
                      body: Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          // 零重影转场协调：当路由正在做单图层展开/归位时隐藏内部主图
                          ValueListenableBuilder<bool>(
                            valueListenable:
                                widget.hideViewerPhotoNotifier ??
                                _neverHideFallback,
                            builder: (context, hideMainPhoto, _) {
                              return Visibility(
                                visible: !hideMainPhoto,
                                maintainState: true,
                                maintainAnimation: true,
                                maintainSize: true,
                                child: Transform.translate(
                                  offset: _pullOffset,
                                  child: Transform.scale(
                                    scale: _pullScale,
                                    child: AnimatedBuilder(
                                      animation: Listenable.merge(<Listenable>[
                                        _flipController,
                                        _peekController,
                                      ]),
                                      builder: (context, _) {
                                        final peekV = _peekController.value * 0.045;
                                        final v =
                                            (_flipController.value + peekV).clamp(
                                              0.0,
                                              1.0,
                                            );
                                        final angleX = -v * math.pi;
                                        final angleY =
                                            math.sin(v * math.pi) * 0.08;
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
                                                  transform:
                                                      Matrix4.rotationX(math.pi),
                                                  child: ValueListenableBuilder<
                                                    Offset
                                                  >(
                                                    valueListenable:
                                                        TiltSensorService
                                                            .instance
                                                            .tilt,
                                                    builder:
                                                        (context, tilt, _) {
                                                      return _FloatingCrystalPostcard(
                                                        photo: currentPhoto,
                                                        whispers: whispers,
                                                        activeAuthor:
                                                            _activeAuthor,
                                                        authorOptions:
                                                            _authorOptions(),
                                                        theme: theme,
                                                        tilt: tilt,
                                                        textController:
                                                            _whisperController,
                                                        scrollController:
                                                            _whisperScrollController,
                                                        disableListScroll:
                                                            _isDraggingFlipDown,
                                                        onAuthorChanged: (
                                                          author,
                                                        ) {
                                                          V3HapticsBridge.trigger(
                                                            'glass_switch',
                                                          );
                                                          setState(
                                                            () =>
                                                                _activeAuthor =
                                                                    author,
                                                          );
                                                        },
                                                        onSubmit: () =>
                                                            _submitWhisper(
                                                              currentPhoto,
                                                            ),
                                                        onFlipBack: () =>
                                                            _snapFlipTo(false),
                                                        onExportPostcard: () =>
                                                            showPostcardExportSheet(
                                                              context,
                                                              entry:
                                                                  currentEntry,
                                                              libraryStore: widget
                                                                  .libraryStore,
                                                              interactionStore:
                                                                  widget
                                                                      .interactionStore,
                                                              theme: theme,
                                                            ),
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
                                                      entries,
                                                      currentPhoto,
                                                      theme,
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
                                                                  Colors
                                                                      .transparent,
                                                                  Colors.white
                                                                      .withValues(
                                                                        alpha:
                                                                            0.24 *
                                                                            math.sin(
                                                                              v * math.pi,
                                                                            ),
                                                                      ),
                                                                  theme.accent
                                                                      .withValues(
                                                                        alpha:
                                                                            0.16 *
                                                                            math.sin(
                                                                              v * math.pi,
                                                                            ),
                                                                      ),
                                                                  Colors
                                                                      .transparent,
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
                                  ),
                                ),
                              );
                            },
                          ),

                          // 顶部极简透明返回、页码与更多管理菜单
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
                                    padding: const EdgeInsets.fromLTRB(
                                      10,
                                      6,
                                      12,
                                      8,
                                    ),
                                    child: Row(
                                      children: <Widget>[
                                        Semantics(
                                          button: true,
                                          label: _isFlipped ? '翻回正面' : '返回相册',
                                          child: IconButton(
                                            onPressed:
                                                _exitViewerWithCurrentRect,
                                            style: IconButton.styleFrom(
                                              minimumSize: const Size(
                                                AppTheme.minTapTarget,
                                                AppTheme.minTapTarget,
                                              ),
                                              foregroundColor: theme.textPrimary,
                                            ),
                                            icon: const Icon(
                                              Icons.arrow_back_ios_new_rounded,
                                              size: 20,
                                            ),
                                            tooltip: '返回',
                                          ),
                                        ),
                                        const Spacer(),
                                        if (!_isFlipped) ...<Widget>[
                                          Text(
                                            indexText,
                                            style: AppTheme.eyebrowStyle
                                                .copyWith(
                                                  fontSize: 12,
                                                  letterSpacing: 1.6,
                                                  color: theme.textPrimary
                                                      .withValues(alpha: 0.88),
                                                ),
                                          ),
                                          const SizedBox(width: 6),
                                          IconButton(
                                            tooltip: '更多操作',
                                            onPressed: () => _openMoreActions(
                                              currentEntry,
                                              theme,
                                            ),
                                            style: IconButton.styleFrom(
                                              minimumSize: const Size(42, 42),
                                              foregroundColor: theme.textPrimary,
                                            ),
                                            icon: const Icon(
                                              Icons.more_horiz_rounded,
                                              size: 22,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),

                          // 极简正面底部：自适应背景过渡 + 短句地点 + 右下呼吸星芒 + 底端上滑提示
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
                                          theme.surfacePrimary.withValues(
                                            alpha: 0.90,
                                          ),
                                          theme.surfacePrimary.withValues(
                                            alpha: 0.44,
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
                                          24,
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
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: <Widget>[
                                                      Text(
                                                        '${currentPhoto.timeLabel} · ${currentPhoto.caption}',
                                                        style: AppTheme
                                                            .captionLightStyle
                                                            .copyWith(
                                                              fontSize: 15,
                                                              color: theme
                                                                  .textPrimary,
                                                            ),
                                                      ),
                                                      const SizedBox(height: 4),
                                                      Text(
                                                        '${currentPhoto.location} · ${currentPhoto.weatherTag}',
                                                        style: AppTheme
                                                            .secondaryMetaStyle
                                                            .copyWith(
                                                              fontSize: 11.5,
                                                              color: theme
                                                                  .textSecondary,
                                                            ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                                const SizedBox(width: 12),
                                                ValueListenableBuilder<int>(
                                                  valueListenable: widget
                                                      .interactionStore
                                                      .extraHeartListenableFor(
                                                        currentPhoto.id,
                                                      ),
                                                  builder: (context, extra, _) {
                                                    return _BreathingSparkleBadge(
                                                      key: _heartButtonKey,
                                                      hearts:
                                                          currentPhoto
                                                              .initialHearts +
                                                          extra,
                                                      theme: theme,
                                                      onTap: () =>
                                                          _triggerHeartSparkle(
                                                            currentPhoto,
                                                          ),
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
                                                        decoration:
                                                            BoxDecoration(
                                                              borderRadius:
                                                                  BorderRadius.circular(
                                                                    99,
                                                                  ),
                                                              color: theme
                                                                  .accent
                                                                  .withValues(
                                                                    alpha: 0.72,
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
                                                              letterSpacing:
                                                                  1.0,
                                                              color: theme
                                                                  .textSecondary
                                                                  .withValues(
                                                                    alpha: 0.85,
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

                          Positioned.fill(
                            child: SparkleBurstOverlay(
                              controller: _sparkleController,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
        },
      ),
    );
  }

  Widget _buildFrontPhotoPageView(
    MediaQueryData media,
    bool reduceMotion,
    List<LibraryPhotoEntry> entries,
    PhotoItem currentPhoto,
    AdaptivePhotoTheme theme,
  ) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTapUp: (details) => _handleSurfaceTapUp(details, currentPhoto),
      onDoubleTapDown: (details) => _doubleTapGlobalPos = details.globalPosition,
      onDoubleTap: () => _handleDoubleTapHeartAt(
        _doubleTapGlobalPos ?? MediaQuery.sizeOf(context).center(Offset.zero),
        currentPhoto,
      ),
      onLongPressStart: _handleWandStart,
      onLongPressMoveUpdate: _handleWandMove,
      onLongPressEnd: (_) => _handleWandEnd(),
      onLongPressCancel: _handleWandEnd,
      child: ExtendedImageGesturePageView.builder(
        controller: _pageController,
        itemCount: entries.length,
        scrollDirection: Axis.horizontal,
        onPageChanged: (index) {
          setState(() {
            _currentIndex = index;
          });
          _syncZoomHandle(index);
          _precacheNeighbors(index);
        },
        itemBuilder: (context, index) {
          final photo = entries[index].photo;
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
            enableSlideOutPage: false,
            gaplessPlayback: true,
            clearMemoryCacheWhenDispose: false,
            filterQuality: FilterQuality.medium,
            semanticLabel: '${photo.timeLabel}，${photo.caption}',
            initGestureConfigHandler: (state) {
              return GestureConfig(
                minScale: 0.78,
                maxScale: 3.0,
                initialScale: 1.0,
                speed: 1.0,
                inertialSpeed: 100.0,
                inPageView: true,
                initialAlignment: InitialAlignment.center,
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
                  return Center(
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: theme.accent,
                      ),
                    ),
                  );
                case LoadState.completed:
                  return null;
                case LoadState.failed:
                  return Center(
                    child: Text(
                      '照片暂时无法显示',
                      style: AppTheme.captionLightStyle.copyWith(
                        color: theme.textPrimary,
                      ),
                    ),
                  );
              }
            },
          );

          if (reduceMotion) {
            return imageWidget;
          }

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

class _SheetActionTile extends StatelessWidget {
  const _SheetActionTile({
    required this.icon,
    required this.label,
    required this.theme,
    required this.onTap,
    this.isDestructive = false,
  });

  final IconData icon;
  final String label;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;
  final bool isDestructive;

  @override
  Widget build(BuildContext context) {
    final Color fg = isDestructive
        ? (theme.isLight ? const Color(0xFFB3394A) : const Color(0xFFFF8F9B))
        : theme.textPrimary;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 20, color: fg),
            const SizedBox(width: 14),
            Text(
              label,
              style: AppTheme.bodyStyle.copyWith(color: fg, fontSize: 15),
            ),
          ],
        ),
      ),
    );
  }
}

class _BreathingSparkleBadge extends StatefulWidget {
  const _BreathingSparkleBadge({
    super.key,
    required this.hearts,
    required this.theme,
    required this.onTap,
  });

  final int hearts;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  State<_BreathingSparkleBadge> createState() => _BreathingSparkleBadgeState();
}

class _BreathingSparkleBadgeState extends State<_BreathingSparkleBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _popCtrl;
  late final Animation<double> _popScale;

  @override
  void initState() {
    super.initState();
    _popCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    );
    _popScale = TweenSequence<double>(<TweenSequenceItem<double>>[
      TweenSequenceItem<double>(
        tween: Tween<double>(
          begin: 1.0,
          end: 1.22,
        ).chain(CurveTween(curve: Curves.easeOutCubic)),
        weight: 45,
      ),
      TweenSequenceItem<double>(
        tween: Tween<double>(
          begin: 1.22,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeOutBack)),
        weight: 55,
      ),
    ]).animate(_popCtrl);
  }

  @override
  void didUpdateWidget(covariant _BreathingSparkleBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.hearts > oldWidget.hearts &&
        !MediaQuery.disableAnimationsOf(context)) {
      _popCtrl.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _popCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: '点亮心动微光，当前 ${widget.hearts} 次',
      child: ScaleTransition(
        scale: _popScale,
        child: SpringPressable(
          onTap: widget.onTap,
          borderRadius: 999,
          rippleColor: widget.theme.accent,
          hapticCue: 'light_tap',
          child: LiquidGlassContainer(
            borderRadius: 999,
            blurSigma: 0,
            enableBlur: false,
            fillColor: widget.theme.glassFillElevated,
            theme: widget.theme,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(Icons.auto_awesome, size: 16, color: widget.theme.accent),
                const SizedBox(width: 5),
                Text(
                  '${widget.hearts}',
                  style: AppTheme.eyebrowStyle.copyWith(
                    fontSize: 12,
                    letterSpacing: 0.6,
                    color: widget.theme.textPrimary,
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

/// 背面「悬浮磨砂水晶明信片」：自适应明暗 + 顶部下拉翻回引导 + 杂志引文体悄悄话 + 细下划线输入栏。
class _FloatingCrystalPostcard extends StatelessWidget {
  const _FloatingCrystalPostcard({
    required this.photo,
    required this.whispers,
    required this.activeAuthor,
    required this.authorOptions,
    required this.theme,
    required this.tilt,
    required this.textController,
    required this.scrollController,
    this.disableListScroll = false,
    required this.onAuthorChanged,
    required this.onSubmit,
    required this.onFlipBack,
    required this.onExportPostcard,
  });

  final PhotoItem photo;
  final List<WhisperNote> whispers;
  final String activeAuthor;
  final List<String> authorOptions;
  final AdaptivePhotoTheme theme;
  final Offset tilt;
  final TextEditingController textController;
  final ScrollController scrollController;
  final bool disableListScroll;
  final ValueChanged<String> onAuthorChanged;
  final VoidCallback onSubmit;
  final VoidCallback onFlipBack;
  final VoidCallback onExportPostcard;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final String nextAuthor = authorOptions.length >= 2
        ? (activeAuthor == authorOptions[0]
              ? authorOptions[1]
              : authorOptions[0])
        : (activeAuthor == '小满' ? '阿泽' : '小满');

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
            blurSigma: 12,
            theme: theme,
            tilt: tilt,
            fillColor: theme.glassFillElevated,
            padding: const EdgeInsets.fromLTRB(22, 12, 22, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Center(
                  child: Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: '下拉翻回正面',
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onFlipBack,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Container(
                              width: 34,
                              height: 3,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(99),
                                color: theme.accent.withValues(alpha: 0.45),
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              '下拉翻回正面',
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 10.5,
                                letterSpacing: 1.0,
                                color: theme.textSecondary.withValues(
                                  alpha: 0.72,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '${photo.dateLabel} · ${photo.timeLabel} · ${photo.weatherTag}',
                            style: AppTheme.eyebrowStyle.copyWith(
                              fontSize: 11,
                              letterSpacing: 1.5,
                              color: theme.accent,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            photo.location,
                            style: AppTheme.albumTitleStyle.copyWith(
                              fontSize: 22,
                              letterSpacing: 1.2,
                              color: theme.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            FilmExifHelper.tagFor(photo),
                            style: AppTheme.secondaryMetaStyle.copyWith(
                              fontSize: 11,
                              letterSpacing: 0.8,
                              color: theme.accent.withValues(alpha: 0.80),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Semantics(
                      button: true,
                      label: '导出明信片',
                      child: SpringPressable(
                        onTap: onExportPostcard,
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.cardSurfaceBg,
                            border: Border.all(color: theme.cardBorderColor),
                          ),
                          child: Icon(
                            Icons.auto_awesome_mosaic_outlined,
                            size: 16,
                            color: theme.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Container(height: 0.75, color: theme.dividerColor),
                const SizedBox(height: 14),
                Expanded(
                  child: whispers.isEmpty
                      ? Center(
                          child: Text(
                            '写下这一刻想告诉对方的话吧',
                            style: AppTheme.secondaryMetaStyle.copyWith(
                              fontStyle: FontStyle.italic,
                              color: theme.textSecondary,
                            ),
                          ),
                        )
                      : ListView.separated(
                          controller: scrollController,
                          physics: disableListScroll
                              ? const NeverScrollableScrollPhysics()
                              : const BouncingScrollPhysics(),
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
                                    color: index.isEven
                                        ? theme.accent.withValues(alpha: 0.80)
                                        : theme.textSecondary.withValues(
                                            alpha: 0.55,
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
                                                color: theme.textPrimary,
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
                                                  color: theme.accent
                                                      .withValues(alpha: 0.88),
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
                Container(
                  padding: const EdgeInsets.only(bottom: 4),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: theme.accent.withValues(alpha: 0.55),
                        width: 1.0,
                      ),
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onAuthorChanged(nextAuthor),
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
                              color: theme.accent,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: TextField(
                          controller: textController,
                          style: AppTheme.bodyStyle.copyWith(
                            fontSize: 14,
                            color: theme.textPrimary,
                          ),
                          cursorColor: theme.accent,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => onSubmit(),
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            hintText: '写一句此刻想说的话…',
                            hintStyle: AppTheme.secondaryMetaStyle.copyWith(
                              fontSize: 13,
                              color: theme.textSecondary.withValues(alpha: 0.65),
                            ),
                          ),
                        ),
                      ),
                      SpringPressable(
                        onTap: onSubmit,
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        hapticCue: 'light_tap',
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          child: Text(
                            '记下',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: theme.accent,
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
