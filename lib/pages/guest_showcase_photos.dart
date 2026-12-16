import 'dart:async';

import 'package:extended_image/extended_image.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/motion_player_service.dart';
import '../services/sync/media_reference_guard.dart';
import '../utils/image_providers.dart';
import '../theme/theme_typography.dart';

/// Read-only photo stage. The caller owns access control and the unlock UI.
class GuestShowcasePhotos extends StatefulWidget {
  const GuestShowcasePhotos({
    super.key,
    required this.photos,
    required this.initialId,
  });

  final List<PhotoItem> photos;
  final String initialId;

  @override
  State<GuestShowcasePhotos> createState() => _GuestShowcasePhotosState();
}

class _GuestShowcasePhotosState extends State<GuestShowcasePhotos>
    with WidgetsBindingObserver {
  final _player = MotionPlayerService.instance;
  late ExtendedPageController _pages;
  late int _index;
  late int _owner;
  late VoidCallback _releaseMedia;
  StreamSubscription<MotionPlayerEvent>? _events;
  MotionPlayerSession? _session;
  Timer? _prepareTimeout;
  int _generation = 0;
  bool _preparing = false;
  bool _firstFrame = false;
  bool _leaseReady = false;
  bool _resumed = true;
  bool _zoomed = false;

  int _indexFor(String id, List<PhotoItem> photos) {
    final index = photos.indexWhere((photo) => photo.id == id);
    return index < 0 ? 0 : index;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _index = _indexFor(widget.initialId, widget.photos);
    _pages = ExtendedPageController(initialPage: _index);
    _owner = _player.acquireOwnerToken();
    _releaseMedia = MediaReferenceGuard.acquire();
    _events = _player.events.listen(_onEvent);
    unawaited(_confirmLease());
  }

  Future<void> _confirmLease() async {
    try {
      await MediaReferenceGuard.syncTrimBarrier();
      if (mounted) setState(() => _leaseReady = true);
    } catch (_) {
      // Leave the stage blank when cleanup cannot confirm the reader lease.
    }
  }

  @override
  void didUpdateWidget(covariant GuestShowcasePhotos oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldPhotos = oldWidget.photos;
    final newPhotos = widget.photos;
    // The controller only prunes the immutable snapshot, never edits it.
    if (identical(oldPhotos, newPhotos)) return;
    if (oldPhotos.length == newPhotos.length &&
        oldPhotos.asMap().entries.every((entry) {
          final next = newPhotos[entry.key];
          final old = entry.value;
          return old.id == next.id &&
              old.assetPath == next.assetPath &&
              old.motionVideoPath == next.motionVideoPath;
        })) {
      return;
    }
    final currentId = oldPhotos.isNotEmpty && _index < oldPhotos.length
        ? oldPhotos[_index].id
        : widget.initialId;
    _stop(notify: false);
    _zoomed = false;
    _index = _indexFor(currentId, newPhotos);
    final previous = _pages;
    _pages = ExtendedPageController(initialPage: _index);
    WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    if (!_resumed) _stop();
  }

  void _onEvent(MotionPlayerEvent event) {
    if (!mounted || event.textureId != _session?.textureId) return;
    if (event.type == MotionPlayerEventType.firstFrame &&
        !event.pausedByLifecycle) {
      _prepareTimeout?.cancel();
      setState(() => _firstFrame = true);
    } else {
      _stop();
    }
  }

  void _stop({bool notify = true}) {
    _generation++;
    _prepareTimeout?.cancel();
    _prepareTimeout = null;
    final session = _session;
    final wasPreparing = _preparing;
    _session = null;
    _preparing = false;
    _firstFrame = false;
    if (session != null) {
      unawaited(_player.disposeTexture(session.textureId));
    } else if (wasPreparing) {
      unawaited(_player.disposeTexture(null, _owner));
    }
    if (notify && mounted) setState(() {});
  }

  Future<void> _play(PhotoItem photo) async {
    if (!_resumed ||
        !_leaseReady ||
        _zoomed ||
        !photo.isLivePhoto ||
        !photo.hasLocalMotionVideo) {
      return;
    }
    _stop();
    _owner = _player.acquireOwnerToken();
    final generation = _generation;
    _preparing = true;
    _prepareTimeout = Timer(const Duration(seconds: 5), () {
      if (mounted && generation == _generation) _stop();
    });
    final session = await _player.prepare(
      photo.motionVideoPath!,
      muted: false,
      ownerToken: _owner,
      motionWidth: photo.motionWidth,
      motionHeight: photo.motionHeight,
      motionRotation: photo.motionRotation,
    );
    if (!mounted ||
        generation != _generation ||
        !_resumed ||
        widget.photos.isEmpty ||
        widget.photos[_index].id != photo.id) {
      if (session != null) unawaited(_player.disposeTexture(session.textureId));
      return;
    }
    _preparing = false;
    if (session == null) {
      _stop();
      return;
    }
    _session = session;
    if (!await _player.play(session.textureId)) {
      if (mounted && generation == _generation) _stop();
      return;
    }
    if (!mounted || generation != _generation) {
      unawaited(_player.disposeTexture(session.textureId));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop(notify: false);
    unawaited(_events?.cancel());
    _pages.dispose();
    _releaseMedia();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_leaseReady || widget.photos.isEmpty) return const SizedBox.shrink();
    final size = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        NotificationListener<ScrollStartNotification>(
          onNotification: (event) {
            if (event.metrics.axis == Axis.horizontal) _stop();
            return false;
          },
          child: ExtendedImageGesturePageView.builder(
            key: ValueKey(_pages),
            controller: _pages,
            itemCount: widget.photos.length,
            onPageChanged: (index) {
              _stop();
              _zoomed = false;
              setState(() => _index = index);
            },
            itemBuilder: (context, index) {
              final photo = widget.photos[index];
              final provider = photo.isAnimatedImage
                  ? PhotoImageProviders.stillFullScreen(
                      photo.assetPath,
                      logicalScreenWidth: size.width,
                      devicePixelRatio: dpr,
                    )
                  : PhotoImageProviders.fullZoomable(
                      photo.assetPath,
                      logicalScreenWidth: size.width,
                      devicePixelRatio: dpr,
                    );
              return GestureDetector(
                key: ValueKey('guest_photo_${photo.id}'),
                onLongPress: index == _index ? () => _play(photo) : null,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ExcludeSemantics(
                      child: ExtendedImage(
                        key: ValueKey((photo.id, photo.assetPath)),
                        image: provider,
                        fit: BoxFit.contain,
                        mode: ExtendedImageMode.gesture,
                        enableSlideOutPage: false,
                        initGestureConfigHandler: (_) => GestureConfig(
                          minScale: 1,
                          maxScale: 3,
                          initialScale: 1,
                          inPageView: true,
                          gestureDetailsIsChanged: (details) {
                            if (index != _index) return;
                            final zoomed = (details?.totalScale ?? 1) > 1.04;
                            if (zoomed &&
                                !_zoomed &&
                                (_session != null || _preparing)) {
                              _stop();
                            }
                            _zoomed = zoomed;
                          },
                        ),
                        loadStateChanged: (state) =>
                            state.extendedImageLoadState == LoadState.failed
                            ? Center(
                                child: Text(
                                  '照片暂时无法显示',
                                  style: ThemeTypography.bodyStyle(
                                    color: Colors.white70,
                                  ),
                                ),
                              )
                            : null,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        if (_firstFrame && _session != null)
          IgnorePointer(
            child: Center(
              child: AspectRatio(
                aspectRatio: _session!.aspectRatio ?? 1,
                child: Texture(textureId: _session!.textureId),
              ),
            ),
          ),
      ],
    );
  }
}
