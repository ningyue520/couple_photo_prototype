import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:extended_image/extended_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/voice_note_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/haptics_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/motion_player_service.dart';
import '../services/rituals_store.dart';
import '../services/sound_service.dart';
import '../services/tilt_sensor_service.dart';
import '../services/vault_service.dart';
import '../services/vault_store.dart';
import '../services/voice_note_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../utils/couple_label_parser.dart';
import '../utils/image_providers.dart';
import '../widgets/album_action_sheets.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/memory_search_sheet.dart';
import '../widgets/photo_zoom_route.dart';
import '../widgets/postcard_export_sheet.dart';
import '../widgets/silk_shader_canvas.dart';
import '../widgets/sparkle_burst_overlay.dart';
import '../widgets/viewer_exif_darkroom_sheet.dart';
import '../widgets/viewer_filmstrip_scrubber.dart';
import 'love_bucket_list_page.dart';
import 'time_curtain_compare_page.dart';
import 'time_frame_camera_page.dart';
import 'vault_gate_page.dart';
import 'viewer/viewer_display_controller.dart';
import 'viewer/viewer_overlay_chrome.dart';
import 'viewer/viewer_postcard_back.dart';

/// 页面二：全屏看图页（V4 零重影单图层转场 × 随手多维返回 × 真·随图自适应明暗配色 × 3D 翻面水晶明信片）。
class PhotoViewerPage extends StatefulWidget {
  const PhotoViewerPage({
    super.key,
    required this.entries,
    required this.initialIndex,
    required this.interactionStore,
    required this.libraryStore,
    required this.thumbnailProviders,
    this.ritualsStore,
    this.zoomHandle,
    this.hideViewerPhotoNotifier,
    this.hiddenSourcePhotoIdNotifier,
    this.onRequestEditPhoto,
    this.onRequestMovePhoto,
    this.followRelocatedEntries,
  });

  final List<LibraryPhotoEntry> entries;
  final int initialIndex;
  final MemoryInteractionStore interactionStore;
  final AlbumLibraryStore libraryStore;
  final Map<String, ImageProvider> thumbnailProviders;
  final RitualsStore? ritualsStore;
  final PhotoZoomHandle? zoomHandle;
  final ValueListenable<bool>? hideViewerPhotoNotifier;
  final ValueNotifier<String?>? hiddenSourcePhotoIdNotifier;
  final Future<void> Function(BuildContext context, LibraryPhotoEntry entry)?
  onRequestEditPhoto;
  final Future<void> Function(BuildContext context, LibraryPhotoEntry entry)?
  onRequestMovePhoto;
  final bool? followRelocatedEntries;

  @override
  State<PhotoViewerPage> createState() => _PhotoViewerPageState();
}

class _PullTransformState {
  const _PullTransformState(this.offset, this.scale);

  static const zero = _PullTransformState(Offset.zero, 1.0);

  final Offset offset;
  final double scale;

  bool get isZero => offset == Offset.zero && scale == 1.0;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _PullTransformState &&
          other.offset == offset &&
          other.scale == scale;

  @override
  int get hashCode => Object.hash(offset, scale);
}

class _MotionPlaybackState {
  const _MotionPlaybackState({
    this.textureId,
    this.photoId,
    this.videoAspectRatio,
    this.isLivePlaying = false,
    this.hasFirstFrame = false,
    this.mountTexture = false,
    this.isAnimatedImagePaused = false,
  });

  static const idle = _MotionPlaybackState();

  final int? textureId;
  final String? photoId;
  final double? videoAspectRatio;
  final bool isLivePlaying;
  final bool hasFirstFrame;
  final bool mountTexture;
  final bool isAnimatedImagePaused;

  _MotionPlaybackState copyWith({
    int? textureId,
    bool clearTexture = false,
    String? photoId,
    bool clearPhotoId = false,
    double? videoAspectRatio,
    bool clearAspectRatio = false,
    bool? isLivePlaying,
    bool? hasFirstFrame,
    bool? mountTexture,
    bool? isAnimatedImagePaused,
  }) {
    return _MotionPlaybackState(
      textureId: clearTexture ? null : (textureId ?? this.textureId),
      photoId: clearPhotoId ? null : (photoId ?? this.photoId),
      videoAspectRatio: clearAspectRatio
          ? null
          : (videoAspectRatio ?? this.videoAspectRatio),
      isLivePlaying: isLivePlaying ?? this.isLivePlaying,
      hasFirstFrame: hasFirstFrame ?? this.hasFirstFrame,
      mountTexture: mountTexture ?? this.mountTexture,
      isAnimatedImagePaused:
          isAnimatedImagePaused ?? this.isAnimatedImagePaused,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _MotionPlaybackState &&
          other.textureId == textureId &&
          other.photoId == photoId &&
          other.videoAspectRatio == videoAspectRatio &&
          other.isLivePlaying == isLivePlaying &&
          other.hasFirstFrame == hasFirstFrame &&
          other.mountTexture == mountTexture &&
          other.isAnimatedImagePaused == isAnimatedImagePaused;

  @override
  int get hashCode => Object.hash(
    textureId,
    photoId,
    videoAspectRatio,
    isLivePlaying,
    hasFirstFrame,
    mountTexture,
    isAnimatedImagePaused,
  );
}

class _PhotoViewerPageState extends State<PhotoViewerPage>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static final ValueNotifier<bool> _neverHideFallback = ValueNotifier<bool>(false);
  late final ExtendedPageController _pageController;
  final Map<String, GlobalKey<ExtendedImageGestureState>> _gestureKeys =
      <String, GlobalKey<ExtendedImageGestureState>>{};
  final Map<String, double> _resolvedAspects = <String, double>{};

  late final AnimationController _flipController;
  late final AnimationController _peekController;
  late final AnimationController _pullResetController;
  late final AnimationController _doubleTapZoomController;
  VoidCallback? _doubleTapZoomListener;
  final ValueNotifier<_PullTransformState> _pullState =
      ValueNotifier<_PullTransformState>(_PullTransformState.zero);
  final ValueNotifier<bool> _isPullingDownNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<_MotionPlaybackState> _motionState =
      ValueNotifier<_MotionPlaybackState>(_MotionPlaybackState.idle);
  final ValueNotifier<bool> _isZoomedNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _isHighZoomNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _isAppResumedNotifier = ValueNotifier<bool>(true);
  late final ValueNotifier<bool> _isRouteHidingNotifier;
  late final Listenable _motionControlListenable;
  StreamSubscription<MotionPlayerEvent>? _motionEventSub;
  Timer? _motionAutoPlayTimer;
  Timer? _motionFirstFrameFallbackTimer;
  Timer? _motionFadeDisposeTimer;
  int _motionSessionGen = 0;
  late final int _motionOwnerToken;
  String? _autoPlayedLivePhotoId;
  _PullTransformState _pullResetStart = _PullTransformState.zero;
  bool _isPullResetting = false;
  int _pullResetGeneration = 0;
  final ScrollController _whisperScrollController = ScrollController();
  final SparkleBurstController _sparkleController = SparkleBurstController();
  final GlobalKey _heartButtonKey = GlobalKey();
  final GlobalKey _backCardKey = GlobalKey();
  final GlobalKey _backTopHandleKey = GlobalKey();
  final GlobalKey _backVoiceZoneKey = GlobalKey();
  final GlobalKey _backInputZoneKey = GlobalKey();
  final GlobalKey _filmstripZoneKey = GlobalKey();
  final GlobalKey _wideSpreadBackKey = GlobalKey();
  final TextEditingController _whisperController = TextEditingController();
  final FocusNode _whisperFocusNode = FocusNode();
  final ValueNotifier<bool> _isCurrentVoicePlayingNotifier =
      ValueNotifier<bool>(false);
  bool _viewerVoiceSessionRequested = false;

  // 缓存配对原图结果，避免 build 内全库 O(N) 扫描
  int _pairedOriginLibraryRev = -1;
  String? _pairedOriginPhotoId;
  String? _pairedOriginTargetId;
  PhotoItem? _cachedPairedOrigin;

  Timer? _flipPeekTimer;
  Offset? _doubleTapGlobalPos;
  int _lastDoubleTapHeartMs = 0;
  Timer? _doubleTapZoomCooldownTimer;
  bool _doubleTapZoomCooldown = false;
  ViewerOrientationLockMode _orientationLockMode =
      ViewerDisplayController.orientationLockMode;
  Orientation? _lastKnownOrientation;
  bool _showPureRotationHint = false;
  Timer? _pureRotationHintTimer;
  bool _isScrubbingFilmstrip = false;
  bool _isTouchingFilmstrip = false;
  bool _darkroomSheetOpen = false;
  bool _wideSpreadSnapshot = false;
  double _frontStageWidth = 0.0;

  late int _currentIndex;
  late bool _followRelocatedEntries;
  int _lastPageDirection = 1;
  int _precacheEpoch = 0;
  int _activePrecacheCount = 0;
  final List<({int epoch, ImageProvider provider})> _precacheQueue =
      <({int epoch, ImageProvider provider})>[];
  bool _showOverlay = true;
  bool _isPureModeImmersive = false;
  bool _isPopping = false;
  bool _deletingPhoto = false;
  bool _isTrashBusy = false;
  bool _isFlipped = false;
  String? _lastActivePhotoId;
  late String _activeAuthor;

  // 单指向下跟手拉回 / 向上 3D 掀卡翻面 / 背面下拉翻回指针状态
  int _activePointers = 0;
  int? _trackingPointer;
  Offset? _pointerStartPos;
  Offset? _flipDragAnchorPos;
  double _flipDragStartValue = 0.0;
  bool _flipDragStartedOnBack = false;
  bool _pointerInterruptedFlip = false;
  VelocityTracker? _velocityTracker;
  bool _isDraggingFlipUp = false;
  bool _isDraggingFlipDown = false;
  bool _isPullingDown = false;
  bool _magneticSnapFired = false;

  // 双指捏合退出追踪
  bool _pinchStartedUnzoomed = false;
  double _pinchMinScaleReached = 1.0;

  // 仙女棒星轨节流记数状态与长按实况/动图/留声重播状态
  Offset? _lastWandHeartPos;
  int _lastWandHeartMs = 0;
  bool _isLongPressReplayingMotion = false;
  bool _isLongPressPlayingVoice = false;
  int _animatedImageReplayGen = 0;

  bool _resolveFollowRelocatedEntries() {
    if (widget.followRelocatedEntries != null) {
      return widget.followRelocatedEntries!;
    }
    if (widget.entries.length <= 1) {
      return true;
    }
    final firstAlbumId = widget.entries.first.album.albumId;
    final allSameAlbum = widget.entries.every(
      (e) => e.album.albumId == firstAlbumId,
    );
    return !allSameAlbum;
  }

  List<LibraryPhotoEntry> get _liveEntries {
    // 跟随仓库同步最新元数据、移册与删除变化
    final List<LibraryPhotoEntry> synced = <LibraryPhotoEntry>[];
    Map<String, LibraryPhotoEntry>? globalByPhotoId;
    for (final entry in widget.entries) {
      final latestAlbum = widget.libraryStore.albumById(entry.album.albumId);
      if (latestAlbum != null) {
        final idx = latestAlbum.photos.indexWhere((p) => p.id == entry.photo.id);
        if (idx >= 0) {
          synced.add(
            LibraryPhotoEntry(album: latestAlbum, photo: latestAlbum.photos[idx]),
          );
          continue;
        }
      }
      if (!_followRelocatedEntries) {
        continue;
      }
      // 跨相册时间线或单图入口移册后从全库回查最新所属相册并刷新 entry.album，
      // 防止照片从看图流凭空消失或单图入口误退出。
      globalByPhotoId ??= <String, LibraryPhotoEntry>{
        for (final candidate in widget.libraryStore.orderedPhotoEntries)
          candidate.photo.id: candidate,
      };
      final relocated = globalByPhotoId[entry.photo.id];
      if (relocated != null) {
        synced.add(relocated);
      }
    }
    return synced;
  }

  AdaptivePhotoTheme _resolveViewerTheme(PhotoItem photo) {
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: widget.libraryStore.effectiveGalleryTheme(),
      photo: photo,
      ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
    );
  }

  @override
  void initState() {
    super.initState();
    _motionOwnerToken = MotionPlayerService.instance.acquireOwnerToken();
    _currentIndex = widget.initialIndex.clamp(
      0,
      math.max(0, widget.entries.length - 1),
    );
    _followRelocatedEntries = _resolveFollowRelocatedEntries();
    _pageController = ExtendedPageController(initialPage: _currentIndex);
    _activeAuthor = _extractFirstAuthor(widget.libraryStore.coupleLabel);

    _flipController = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    );
    _peekController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 480),
    );
    _pullResetController = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    )..addListener(_onPullResetTick);
    _doubleTapZoomController = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    );

    unawaited(ViewerDisplayController.acquireHdrColorMode(mode: 'hdr'));
    unawaited(ViewerDisplayController.acquireLandscapeSupport());

    _isRouteHidingNotifier = ValueNotifier<bool>(
      widget.hideViewerPhotoNotifier?.value ?? false,
    );
    _motionControlListenable = Listenable.merge(<Listenable>[
      _isPullingDownNotifier,
      _motionState,
      _isZoomedNotifier,
      _isRouteHidingNotifier,
      _isAppResumedNotifier,
    ]);
    widget.hideViewerPhotoNotifier?.addListener(_onHideViewerPhotoChanged);
    VoiceNoteService.instance.playbackStateNotifier.addListener(
      _syncCurrentVoicePlaying,
    );
    widget.interactionStore.addListener(_syncCurrentVoicePlaying);
    WidgetsBinding.instance.addObserver(this);
    _motionEventSub = MotionPlayerService.instance.events.listen(
      _onMotionPlayerEvent,
      onError: (_) {},
    );

    TiltSensorService.instance.attach();
    _restoreSystemUi();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncZoomHandle(_currentIndex);
      _precacheNeighbors(_currentIndex);
      _scheduleFlipPeekIfNeeded();
      _maybeAutoPlayCurrentLivePhoto();
      if (!_isRouteHidingNotifier.value &&
          !_motionState.value.isLivePlaying &&
          _currentPhotoOrNull()?.isLivePhoto == true) {
        _scheduleAutoPlayCurrentLivePhoto(
          delay: const Duration(milliseconds: 60),
        );
      }
    });
  }

  @override
  void didUpdateWidget(covariant PhotoViewerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.followRelocatedEntries != widget.followRelocatedEntries ||
        oldWidget.entries != widget.entries) {
      _followRelocatedEntries = _resolveFollowRelocatedEntries();
    }
    if (oldWidget.hideViewerPhotoNotifier != widget.hideViewerPhotoNotifier) {
      oldWidget.hideViewerPhotoNotifier?.removeListener(
        _onHideViewerPhotoChanged,
      );
      widget.hideViewerPhotoNotifier?.addListener(_onHideViewerPhotoChanged);
      final bool hiding = widget.hideViewerPhotoNotifier?.value ?? false;
      if (_isRouteHidingNotifier.value != hiding) {
        _isRouteHidingNotifier.value = hiding;
        if (hiding) {
          _stopLivePhotoPlayback();
        } else {
          _maybeAutoPlayCurrentLivePhoto();
        }
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduceMotionOf(context)) {
      _stopLivePhotoPlayback();
    }
    final Orientation nextOrientation = MediaQuery.orientationOf(context);
    if (_lastKnownOrientation != null &&
        _lastKnownOrientation != nextOrientation) {
      if (!_showOverlay && !_isFlipped && !_isPopping) {
        _triggerPureRotationHint();
      }
    }
    _lastKnownOrientation = nextOrientation;
  }

  void _triggerPureRotationHint({
    Duration duration = const Duration(milliseconds: 2500),
  }) {
    _pureRotationHintTimer?.cancel();
    if (mounted && !_showPureRotationHint) {
      setState(() => _showPureRotationHint = true);
    }
    _pureRotationHintTimer = Timer(duration, () {
      _pureRotationHintTimer = null;
      if (mounted && _showPureRotationHint) {
        setState(() => _showPureRotationHint = false);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final bool resumed = state == AppLifecycleState.resumed;
    if (_isAppResumedNotifier.value == resumed) return;
    _isAppResumedNotifier.value = resumed;
    if (!resumed) {
      _stopLivePhotoPlayback();
      _stopViewerVoiceSession();
    }
  }

  @override
  void dispose() {
    _flipPeekTimer?.cancel();
    _doubleTapZoomCooldownTimer?.cancel();
    _pureRotationHintTimer?.cancel();
    _pureRotationHintTimer = null;
    _motionAutoPlayTimer?.cancel();
    _motionFirstFrameFallbackTimer?.cancel();
    _motionFadeDisposeTimer?.cancel();
    _motionSessionGen += 1;
    unawaited(_motionEventSub?.cancel().catchError((Object _) {}));
    _motionEventSub = null;
    _stopViewerVoiceSession();
    VoiceNoteService.instance.playbackStateNotifier.removeListener(
      _syncCurrentVoicePlaying,
    );
    widget.interactionStore.removeListener(_syncCurrentVoicePlaying);
    widget.hideViewerPhotoNotifier?.removeListener(_onHideViewerPhotoChanged);
    WidgetsBinding.instance.removeObserver(this);
    unawaited(
      MotionPlayerService.instance.disposeTexture(
        _motionState.value.textureId,
        _motionOwnerToken,
      ),
    );
    _precacheQueue.clear();
    TiltSensorService.instance.detach();
    unawaited(ViewerDisplayController.releaseHdrColorMode());
    unawaited(ViewerDisplayController.releaseLandscapeSupport());
    _restoreSystemUi();
    if (_doubleTapZoomListener != null) {
      _doubleTapZoomController.removeListener(_doubleTapZoomListener!);
      _doubleTapZoomListener = null;
    }
    _doubleTapZoomController.dispose();
    _flipController.dispose();
    _peekController.dispose();
    _pullResetController.dispose();
    _pullState.dispose();
    _isPullingDownNotifier.dispose();
    _motionState.dispose();
    _isZoomedNotifier.dispose();
    _isHighZoomNotifier.dispose();
    _isAppResumedNotifier.dispose();
    _isRouteHidingNotifier.dispose();
    _isCurrentVoicePlayingNotifier.dispose();
    _whisperScrollController.dispose();
    _sparkleController.dispose();
    _whisperFocusNode.dispose();
    _whisperController.dispose();
    _pageController.dispose();
    clearGestureDetailsCache();
    super.dispose();
  }

  List<String> _authorOptions() {
    return CoupleLabelParser.authorOptions(widget.libraryStore.coupleLabel);
  }

  String _extractFirstAuthor(String coupleLabel) {
    return CoupleLabelParser.primarySender(coupleLabel);
  }

  String _resolvedActiveAuthor(List<String> options) {
    if (options.contains(_activeAuthor)) {
      return _activeAuthor;
    }
    return options.first;
  }

  void _scheduleFlipPeekIfNeeded() {
    if (widget.interactionStore.hasDiscoveredFlip ||
        AppMotion.reduceMotionOf(context)) {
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

  void _setPureMode(bool pure) {
    _pureRotationHintTimer?.cancel();
    _pureRotationHintTimer = null;
    final nextShowOverlay = !pure;
    if (_showOverlay != nextShowOverlay || _showPureRotationHint) {
      setState(() {
        _showOverlay = nextShowOverlay;
        _showPureRotationHint = false;
      });
    }
    _setSystemImmersive(pure);
  }

  void _setSystemImmersive(bool immersive) {
    if (_isPureModeImmersive == immersive) return;
    _isPureModeImmersive = immersive;
    try {
      SystemChrome.setEnabledSystemUIMode(
        immersive ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );
    } catch (_) {
      // 测试环境忽略
    }
  }

  void _restoreSystemUi() {
    _isPureModeImmersive = false;
    try {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } catch (_) {
      // 忽略异常
    }
  }

  String _voiceTargetKeyFor(String photoId) => 'photo_$photoId';

  void _syncCurrentVoicePlaying() {
    if (!mounted) return;
    final photo = _currentPhotoOrNull();
    bool playing = false;
    if (photo != null) {
      final note = widget.interactionStore.voiceNoteFor(photo.id);
      if (note != null) {
        final pb = VoiceNoteService.instance.playbackStateNotifier.value;
        playing =
            pb.isPlaying &&
            pb.activeTargetKey == _voiceTargetKeyFor(photo.id) &&
            pb.playingFileName == note.voiceFileName;
      }
    }
    if (_isCurrentVoicePlayingNotifier.value != playing) {
      _isCurrentVoicePlayingNotifier.value = playing;
    }
  }

  void _stopViewerVoiceSession() {
    final service = VoiceNoteService.instance;
    final pbTarget = service.playbackStateNotifier.value.activeTargetKey;
    // 无条件中止看图态语音（覆盖 play() 异步返回前的飞行窗口 pbTarget == null）
    if (pbTarget == null ||
        pbTarget.startsWith('photo_') ||
        _viewerVoiceSessionRequested) {
      unawaited(service.stopPlayback());
    }
    _viewerVoiceSessionRequested = false;
    final recState = service.recordStateNotifier.value;
    if (recState.isRecording &&
        (recState.activeTargetKey == null ||
            recState.activeTargetKey!.startsWith('photo_'))) {
      unawaited(service.cancelRecording());
    }
    _isLongPressPlayingVoice = false;
    if (_isCurrentVoicePlayingNotifier.value) {
      _isCurrentVoicePlayingNotifier.value = false;
    }
  }

  Future<void> _toggleCurrentPhotoVoice(
    PhotoItem photo, {
    bool forceStart = false,
  }) async {
    final note = widget.interactionStore.voiceNoteFor(photo.id);
    if (note == null) return;
    final service = VoiceNoteService.instance;
    final targetKey = _voiceTargetKeyFor(photo.id);
    final pb = service.playbackStateNotifier.value;
    final bool isPlayingSelf =
        pb.isPlaying &&
        pb.activeTargetKey == targetKey &&
        pb.playingFileName == note.voiceFileName;
    if (isPlayingSelf && !forceStart) {
      _viewerVoiceSessionRequested = false;
      await service.stopPlayback();
      _syncCurrentVoicePlaying();
      return;
    }
    if (_motionState.value.isLivePlaying) {
      _stopLivePhotoPlayback();
    }
    _viewerVoiceSessionRequested = true;
    await service.play(note, targetKey: targetKey);
    _syncCurrentVoicePlaying();
  }

  void _handleSavePhotoVoiceNote(PhotoItem photo, VoiceNoteAttachment saved) {
    final previous = widget.interactionStore.voiceNoteFor(photo.id);
    if (previous != null && previous.voiceFileName != saved.voiceFileName) {
      final pb = VoiceNoteService.instance.playbackStateNotifier.value;
      if (pb.activeTargetKey == _voiceTargetKeyFor(photo.id) ||
          pb.playingFileName == previous.voiceFileName) {
        unawaited(VoiceNoteService.instance.stopPlayback());
      }
      final externalRefs = widget.ritualsStore?.allCapsuleVoiceFileNames;
      if (externalRefs != null &&
          externalRefs.contains(previous.voiceFileName)) {
        // 旧语音仍被时光胶囊共享引用时先解绑但不删文件，避免 setVoiceNote 内部误删共享文件。
        widget.interactionStore.removeVoiceNote(
          photo.id,
          deleteFileIfUnreferenced: false,
        );
      }
    }
    widget.interactionStore.setVoiceNote(photo.id, saved);
    _syncCurrentVoicePlaying();
  }

  void _handleDeletePhotoVoiceNote(PhotoItem photo) {
    final existing = widget.interactionStore.voiceNoteFor(photo.id);
    if (existing != null) {
      final pb = VoiceNoteService.instance.playbackStateNotifier.value;
      if (pb.activeTargetKey == _voiceTargetKeyFor(photo.id) ||
          pb.playingFileName == existing.voiceFileName) {
        unawaited(VoiceNoteService.instance.stopPlayback());
      }
    }
    widget.interactionStore.removeVoiceNote(
      photo.id,
      externalReferencedVoiceFileNames:
          widget.ritualsStore?.allCapsuleVoiceFileNames,
    );
    _syncCurrentVoicePlaying();
  }

  void _reconcileEntriesAfterMutation() {
    if (!mounted) return;
    final remaining = _liveEntries;
    if (remaining.isEmpty) {
      widget.hiddenSourcePhotoIdNotifier?.value = null;
      if (!_isPopping) {
        _isPopping = true;
        final route = ModalRoute.of(context);
        if (route != null && route.isCurrent) {
          Navigator.of(context).pop();
        } else if (route != null && route.isActive) {
          Navigator.of(context).removeRoute(route);
        }
      }
      return;
    }
    final clamped = _currentIndex.clamp(0, remaining.length - 1);
    final aliveIds = remaining.map((e) => e.photo.id).toSet();
    _gestureKeys.removeWhere((id, _) => !aliveIds.contains(id));
    final currentPhotoId = remaining[clamped].photo.id;
    final bool photoReplaced =
        _lastActivePhotoId != null && _lastActivePhotoId != currentPhotoId;
    if (photoReplaced && !aliveIds.contains(_lastActivePhotoId)) {
      _whisperController.clear();
    }
    _lastActivePhotoId = currentPhotoId;
    _isZoomedNotifier.value = _currentImageScale() > 1.04;
    if (widget.hiddenSourcePhotoIdNotifier?.value != null) {
      widget.hiddenSourcePhotoIdNotifier!.value = null;
    }
    if (_currentIndex != clamped) {
      setState(() {
        _currentIndex = clamped;
      });
    } else {
      setState(() {});
    }
    if (_pageController.hasClients &&
        _pageController.page?.round() != clamped) {
      _pageController.jumpToPage(clamped);
    }
    _syncZoomHandle(clamped);
    _syncCurrentVoicePlaying();
    _scheduleAutoPlayCurrentLivePhoto();
  }

  void _syncZoomHandle(int index) {
    final entries = _liveEntries;
    if (entries.isEmpty || index < 0 || index >= entries.length) return;
    final photo = entries[index].photo;
    final media = MediaQuery.of(context);
    final provider = photo.isAnimatedImage
        ? PhotoImageProviders.stillFullScreen(
            photo.assetPath,
            logicalScreenWidth: media.size.width,
            devicePixelRatio: media.devicePixelRatio,
          )
        : PhotoImageProviders.fullScreen(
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
    if (entries.isEmpty) return;

    _precacheEpoch++;
    _precacheQueue.clear();
    final int dir = _lastPageDirection >= 0 ? 1 : -1;
    final List<int> candidateIndices = <int>[
      index + dir,
      index + 2 * dir,
      index - dir,
    ];
    final Set<int> queued = <int>{};
    for (final neighborIndex in candidateIndices) {
      if (neighborIndex < 0 ||
          neighborIndex >= entries.length ||
          neighborIndex == index ||
          !queued.add(neighborIndex)) {
        continue;
      }
      final photo = entries[neighborIndex].photo;
      final provider = photo.isAnimatedImage
          ? PhotoImageProviders.stillFullScreen(
              photo.assetPath,
              logicalScreenWidth: media.size.width,
              devicePixelRatio: media.devicePixelRatio,
            )
          : PhotoImageProviders.fullScreen(
              photo.assetPath,
              logicalScreenWidth: media.size.width,
              devicePixelRatio: media.devicePixelRatio,
            );
      _precacheQueue.add((epoch: _precacheEpoch, provider: provider));
    }
    _pumpPrecacheQueue();
  }

  void _pumpPrecacheQueue() {
    if (!mounted) return;
    while (_activePrecacheCount < 2 && _precacheQueue.isNotEmpty) {
      final task = _precacheQueue.removeAt(0);
      if (task.epoch != _precacheEpoch) continue;
      _activePrecacheCount++;
      unawaited(
        precacheImage(
          task.provider,
          context,
          onError: (_, _) {},
        ).whenComplete(() {
          _activePrecacheCount = math.max(0, _activePrecacheCount - 1);
          if (mounted) {
            _pumpPrecacheQueue();
          }
        }),
      );
    }
  }

  double _currentImageScale() {
    final photoId = _currentPhotoOrNull()?.id;
    if (photoId == null) return 1.0;
    final state = _gestureKeys[photoId]?.currentState;
    return state?.gestureDetails?.totalScale ?? 1.0;
  }

  PhotoItem? _currentPhotoOrNull() {
    final entries = _liveEntries;
    if (entries.isEmpty) return null;
    final safeIdx = _currentIndex.clamp(0, entries.length - 1);
    return entries[safeIdx].photo;
  }

  bool _isPageSettled() {
    if (!_pageController.hasClients ||
        !_pageController.position.haveDimensions) {
      return true;
    }
    final double? page = _pageController.page;
    if (page == null) return true;
    return (page - _currentIndex).abs() <= 0.02;
  }

  bool _canPlayLivePhotoNow(
    PhotoItem photo, {
    required bool ignoreReduceMotion,
  }) {
    if (!mounted || !photo.isLivePhoto || !photo.hasLocalMotionVideo) {
      return false;
    }
    if (!ignoreReduceMotion && AppMotion.reduceMotionOf(context)) {
      return false;
    }
    if (_isRouteHidingNotifier.value || !_isAppResumedNotifier.value) {
      return false;
    }
    if (_isPopping ||
        _isFlipped ||
        _isDraggingFlipUp ||
        _isDraggingFlipDown ||
        _isPullingDown ||
        _isPullResetting ||
        !_pullState.value.isZero) {
      return false;
    }
    if (_currentImageScale() > 1.04 || _isZoomedNotifier.value) {
      return false;
    }
    if (!_isPageSettled()) {
      return false;
    }
    return true;
  }

  bool _shouldPlayAnimatedImage(
    PhotoItem photo, {
    required int index,
    required int activeIndex,
    required bool isPulling,
    required bool isZoomed,
    required bool isRouteHiding,
    required bool isAppResumed,
    required bool isPausedByUser,
    required bool reduceMotion,
  }) {
    if (!photo.isAnimatedImage) return false;
    if (index != activeIndex) return false;
    if (reduceMotion ||
        isPausedByUser ||
        isRouteHiding ||
        !isAppResumed ||
        isPulling ||
        isZoomed ||
        _isPopping ||
        _isFlipped ||
        _isDraggingFlipUp ||
        _isDraggingFlipDown) {
      return false;
    }
    return true;
  }

  void _onHideViewerPhotoChanged() {
    if (!mounted) return;
    final bool hiding = widget.hideViewerPhotoNotifier?.value ?? false;
    if (_isRouteHidingNotifier.value == hiding) return;
    _isRouteHidingNotifier.value = hiding;
    if (hiding) {
      _stopLivePhotoPlayback();
    } else {
      _maybeAutoPlayCurrentLivePhoto();
    }
  }

  void _scheduleAutoPlayCurrentLivePhoto({
    Duration delay = const Duration(milliseconds: 60),
  }) {
    _motionAutoPlayTimer?.cancel();
    if (!mounted) return;
    _motionAutoPlayTimer = Timer(delay, () {
      _motionAutoPlayTimer = null;
      _maybeAutoPlayCurrentLivePhoto();
    });
  }

  void _maybeAutoPlayCurrentLivePhoto() {
    if (!mounted) return;
    final photo = _currentPhotoOrNull();
    if (photo == null || !photo.isLivePhoto || !photo.hasLocalMotionVideo) {
      return;
    }
    if (_autoPlayedLivePhotoId == photo.id) return;
    if (!_canPlayLivePhotoNow(photo, ignoreReduceMotion: false)) return;
    unawaited(_startLivePhotoPlayback(photo, isManualReplay: false));
  }

  Future<void> _startLivePhotoPlayback(
    PhotoItem photo, {
    required bool isManualReplay,
  }) async {
    if (!mounted || !photo.isLivePhoto || !photo.hasLocalMotionVideo) return;
    if (!_canPlayLivePhotoNow(photo, ignoreReduceMotion: isManualReplay)) {
      return;
    }

    _motionAutoPlayTimer?.cancel();
    _motionAutoPlayTimer = null;
    _motionFirstFrameFallbackTimer?.cancel();
    _motionFirstFrameFallbackTimer = null;
    _motionFadeDisposeTimer?.cancel();
    _motionFadeDisposeTimer = null;

    final int gen = ++_motionSessionGen;
    _autoPlayedLivePhotoId = photo.id;

    // 新播前先收起旧纹理展示，确保零残影且顶部胶囊即时进入播放态
    _motionState.value = _MotionPlaybackState(
      photoId: photo.id,
      isLivePlaying: true,
      isAnimatedImagePaused: _motionState.value.isAnimatedImagePaused,
    );

    // 默认有声直接播放，由系统音量自然控制，画面零多余开关按钮
    final session = await MotionPlayerService.instance.prepare(
      photo.motionVideoPath!,
      muted: false,
      looping: false,
      ownerToken: _motionOwnerToken,
      motionWidth: photo.motionWidth,
      motionHeight: photo.motionHeight,
      motionRotation: photo.motionRotation,
    );

    if (!mounted ||
        gen != _motionSessionGen ||
        _currentPhotoOrNull()?.id != photo.id ||
        !_canPlayLivePhotoNow(photo, ignoreReduceMotion: isManualReplay)) {
      if (session != null) {
        unawaited(MotionPlayerService.instance.disposeTexture(session.textureId));
      }
      if (mounted && gen == _motionSessionGen) {
        _motionState.value = _motionState.value.copyWith(
          clearTexture: true,
          clearPhotoId: true,
          clearAspectRatio: true,
          isLivePlaying: false,
          hasFirstFrame: false,
          mountTexture: false,
        );
      }
      return;
    }

    if (session == null) {
      _motionState.value = _motionState.value.copyWith(
        clearTexture: true,
        clearPhotoId: true,
        clearAspectRatio: true,
        isLivePlaying: false,
        hasFirstFrame: false,
        mountTexture: false,
      );
      return;
    }

    // 先登记活跃 textureId，保证先于 play() 返回到达的 first_frame 事件不会丢失
    _motionState.value = _motionState.value.copyWith(
      textureId: session.textureId,
      photoId: photo.id,
      videoAspectRatio: session.aspectRatio,
      isLivePlaying: true,
      hasFirstFrame: false,
      mountTexture: false,
    );

    final started = await MotionPlayerService.instance.play(session.textureId);
    if (!mounted || gen != _motionSessionGen) {
      unawaited(MotionPlayerService.instance.disposeTexture(session.textureId));
      return;
    }
    if (!started) {
      unawaited(MotionPlayerService.instance.disposeTexture(session.textureId));
      _motionState.value = _motionState.value.copyWith(
        clearTexture: true,
        clearPhotoId: true,
        clearAspectRatio: true,
        isLivePlaying: false,
        hasFirstFrame: false,
        mountTexture: false,
      );
      return;
    }

    // 280ms 首帧安全兜底：防止个别老设备/模拟器未回调 first_frame 导致画面停留在静帧
    _motionFirstFrameFallbackTimer?.cancel();
    _motionFirstFrameFallbackTimer = Timer(
      const Duration(milliseconds: 280),
      () {
        _motionFirstFrameFallbackTimer = null;
        if (!mounted || gen != _motionSessionGen) return;
        final latest = _motionState.value;
        if (latest.textureId == session.textureId &&
            latest.isLivePlaying &&
            !latest.hasFirstFrame) {
          _motionState.value = latest.copyWith(
            hasFirstFrame: true,
            mountTexture: true,
          );
        }
      },
    );
  }

  void _onMotionPlayerEvent(MotionPlayerEvent event) {
    if (!mounted) return;
    final current = _motionState.value;
    if (current.textureId == null || event.textureId != current.textureId) {
      return;
    }
    if (event.pausedByLifecycle) {
      _stopLivePhotoPlayback();
      return;
    }
    switch (event.type) {
      case MotionPlayerEventType.firstFrame:
        _motionFirstFrameFallbackTimer?.cancel();
        _motionFirstFrameFallbackTimer = null;
        if (!current.isLivePlaying) return;
        final double? eventAspect =
            (event.width != null &&
                    event.height != null &&
                    event.width! > 0 &&
                    event.height! > 0)
                ? event.width! / event.height!
                : current.videoAspectRatio;
        _motionState.value = current.copyWith(
          videoAspectRatio: eventAspect,
          hasFirstFrame: true,
          mountTexture: true,
        );
      case MotionPlayerEventType.completed:
        _motionFirstFrameFallbackTimer?.cancel();
        _motionFirstFrameFallbackTimer = null;
        final int completedTextureId = event.textureId;
        final int gen = _motionSessionGen;
        _motionState.value = current.copyWith(
          isLivePlaying: false,
          hasFirstFrame: false,
        );
        _motionFadeDisposeTimer?.cancel();
        _motionFadeDisposeTimer = Timer(const Duration(milliseconds: 160), () {
          _motionFadeDisposeTimer = null;
          if (!mounted || gen != _motionSessionGen) return;
          final latest = _motionState.value;
          if (latest.textureId == completedTextureId && !latest.isLivePlaying) {
            _motionState.value = latest.copyWith(
              clearTexture: true,
              clearPhotoId: true,
              clearAspectRatio: true,
              hasFirstFrame: false,
              mountTexture: false,
            );
          }
          unawaited(
            MotionPlayerService.instance.disposeTexture(completedTextureId),
          );
        });
      case MotionPlayerEventType.error:
        _stopLivePhotoPlayback();
    }
  }

  void _stopLivePhotoPlayback({
    bool clearAutoPlayMark = false,
    bool pauseBeforeDispose = false,
    bool resetAnimatedImagePause = false,
  }) {
    _motionAutoPlayTimer?.cancel();
    _motionAutoPlayTimer = null;
    _motionFirstFrameFallbackTimer?.cancel();
    _motionFirstFrameFallbackTimer = null;
    _motionFadeDisposeTimer?.cancel();
    _motionFadeDisposeTimer = null;
    _motionSessionGen += 1;
    if (clearAutoPlayMark) {
      _autoPlayedLivePhotoId = null;
    }
    final prev = _motionState.value;
    final int? prevTextureId = prev.textureId;
    final bool nextAnimPaused =
        resetAnimatedImagePause ? false : prev.isAnimatedImagePaused;
    if (prev.textureId != null ||
        prev.photoId != null ||
        prev.isLivePlaying ||
        prev.hasFirstFrame ||
        prev.mountTexture ||
        prev.isAnimatedImagePaused != nextAnimPaused) {
      _motionState.value = _MotionPlaybackState(
        isAnimatedImagePaused: nextAnimPaused,
      );
    }
    if (prevTextureId != null) {
      if (pauseBeforeDispose) {
        unawaited(MotionPlayerService.instance.pause(prevTextureId));
      }
      unawaited(MotionPlayerService.instance.disposeTexture(prevTextureId));
    }
  }

  void _handleGestureDetailsChanged(String photoId, GestureDetails? details) {
    if (!mounted || photoId != _currentPhotoOrNull()?.id) return;
    final double scale = details?.totalScale ?? 1.0;
    final bool zoomed = scale > 1.04;
    final bool highZoom = scale > 1.80;
    if (zoomed) {
      _stopLivePhotoPlayback();
    }
    if (_isZoomedNotifier.value == zoomed &&
        _isHighZoomNotifier.value == highZoom) {
      return;
    }
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      if (_isZoomedNotifier.value != zoomed) {
        _isZoomedNotifier.value = zoomed;
      }
      if (_isHighZoomNotifier.value != highZoom) {
        _isHighZoomNotifier.value = highZoom;
      }
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final double latestScale = _currentImageScale();
        final latestZoomed = latestScale > 1.04;
        final latestHighZoom = latestScale > 1.80;
        if (_isZoomedNotifier.value != latestZoomed) {
          _isZoomedNotifier.value = latestZoomed;
        }
        if (_isHighZoomNotifier.value != latestHighZoom) {
          _isHighZoomNotifier.value = latestHighZoom;
        }
      });
    }
  }

  void _handleLongPressStart(
    LongPressStartDetails details,
    PhotoItem currentPhoto,
  ) {
    if (_isFlipped || _isDraggingFlipUp || _isPullingDown || _isPopping) {
      return;
    }
    if (currentPhoto.isMotion) {
      _stopViewerVoiceSession();
      _isLongPressReplayingMotion = true;
      V3HapticsBridge.trigger('light_tap');
      if (_currentImageScale() > 1.04 || _isZoomedNotifier.value) {
        _gestureKeys[currentPhoto.id]?.currentState?.reset();
        _isZoomedNotifier.value = false;
      }
      if (currentPhoto.isLivePhoto && currentPhoto.hasLocalMotionVideo) {
        unawaited(_startLivePhotoPlayback(currentPhoto, isManualReplay: true));
      } else if (currentPhoto.isAnimatedImage) {
        _motionState.value = _motionState.value.copyWith(
          isAnimatedImagePaused: false,
        );
        setState(() {
          _animatedImageReplayGen += 1;
        });
      }
      return;
    }
    if (widget.interactionStore.hasVoiceNote(currentPhoto.id)) {
      final note = widget.interactionStore.voiceNoteFor(currentPhoto.id);
      final pb = VoiceNoteService.instance.playbackStateNotifier.value;
      final bool alreadyPlayingCurrentVoice =
          note != null &&
          pb.isPlaying &&
          pb.activeTargetKey == _voiceTargetKeyFor(currentPhoto.id) &&
          pb.playingFileName == note.voiceFileName;
      if (alreadyPlayingCurrentVoice) {
        _isLongPressReplayingMotion = false;
        _isLongPressPlayingVoice = false;
        return;
      }
      _isLongPressReplayingMotion = false;
      _isLongPressPlayingVoice = true;
      V3HapticsBridge.trigger('light_tap');
      unawaited(_toggleCurrentPhotoVoice(currentPhoto, forceStart: true));
      return;
    }
    _isLongPressReplayingMotion = false;
    _isLongPressPlayingVoice = false;
    _handleWandStart(details);
  }

  void _handleLongPressMove(LongPressMoveUpdateDetails details) {
    if (_isLongPressReplayingMotion || _isLongPressPlayingVoice) return;
    _handleWandMove(details);
  }

  void _handleLongPressEnd() {
    if (_isLongPressReplayingMotion) {
      _isLongPressReplayingMotion = false;
      return;
    }
    if (_isLongPressPlayingVoice) {
      _isLongPressPlayingVoice = false;
      unawaited(VoiceNoteService.instance.stopPlayback());
      return;
    }
    _handleWandEnd();
  }

  Rect _currentDisplayImageRect(PhotoItem photo) {
    final size = MediaQuery.sizeOf(context);
    final Size stageSize = _frontStageWidth > 0 && _frontStageWidth < size.width
        ? Size(_frontStageWidth, size.height)
        : size;
    final baseRect = PhotoZoomRoute.computeContainedPhotoRect(
      screenSize: stageSize,
      photo: photo,
      aspectOverride: _resolvedAspects[photo.id],
    );
    final pull = _pullState.value;
    if (!_isPullingDown && pull.offset == Offset.zero && pull.scale == 1.0) {
      return baseRect;
    }
    final center = baseRect.center + pull.offset;
    return Rect.fromCenter(
      center: center,
      width: baseRect.width * pull.scale,
      height: baseRect.height * pull.scale,
    );
  }

  void _handleDoubleTap(
    ExtendedImageGestureState? gestureState,
    Offset origin,
    PhotoItem photo,
  ) {
    if (widget.libraryStore.viewerDoubleTapZooms) {
      _handleDoubleTapZoomAt(gestureState, origin, photo);
    } else {
      _handleDoubleTapHeartAt(origin, photo);
    }
  }

  void _handleDoubleTapHeartAt(Offset origin, PhotoItem photo) {
    if (_isFlipped || _isPopping) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - _lastDoubleTapHeartMs < 180) return;
    _lastDoubleTapHeartMs = nowMs;
    V3HapticsBridge.trigger('sparkle_charge');
    SoundService.instance.playSfx(AppSoundEffect.sparkle);
    widget.interactionStore.addHearts(photo.id);
    final theme = _resolveViewerTheme(photo);
    _sparkleController.burstHeartAt(
      origin,
      heartColor: theme.accent,
    );
  }

  void _handleDoubleTapZoomAt(
    ExtendedImageGestureState? gestureState,
    Offset globalOrigin,
    PhotoItem photo,
  ) {
    if (_isFlipped || _isPopping || _doubleTapZoomCooldown) return;
    _doubleTapZoomCooldown = true;
    _doubleTapZoomCooldownTimer?.cancel();
    _doubleTapZoomCooldownTimer = Timer(const Duration(milliseconds: 80), () {
      _doubleTapZoomCooldown = false;
    });
    final ExtendedImageGestureState? targetState =
        gestureState ?? _gestureKeys[photo.id]?.currentState;
    if (targetState == null) return;

    final double beginScale =
        (targetState.gestureDetails?.totalScale ?? 1.0).clamp(0.85, 3.0);
    final double endScale = beginScale > 1.08 ? 1.0 : 2.5;
    _stopLivePhotoPlayback();
    HapticsService.instance.trigger(HapticCue.lightTap);

    if (_doubleTapZoomListener != null) {
      _doubleTapZoomController.removeListener(_doubleTapZoomListener!);
      _doubleTapZoomListener = null;
    }
    _doubleTapZoomController.stop();

    if (AppMotion.reduceMotionOf(context)) {
      targetState.handleDoubleTap(
        scale: endScale,
        doubleTapPosition: globalOrigin,
      );
      _isZoomedNotifier.value = endScale > 1.04;
      _isHighZoomNotifier.value = endScale > 1.80;
      return;
    }

    _doubleTapZoomListener = () {
      if (!mounted) return;
      final double t = _doubleTapZoomController.value;
      final double nextScale =
          (beginScale + (endScale - beginScale) * t).clamp(0.85, 3.0);
      targetState.handleDoubleTap(
        scale: nextScale,
        doubleTapPosition: globalOrigin,
      );
      final bool zoomed = nextScale > 1.04;
      final bool highZoom = nextScale > 1.80;
      if (_isZoomedNotifier.value != zoomed) {
        _isZoomedNotifier.value = zoomed;
      }
      if (_isHighZoomNotifier.value != highZoom) {
        _isHighZoomNotifier.value = highZoom;
      }
    };
    _doubleTapZoomController
      ..value = 0.0
      ..addListener(_doubleTapZoomListener!);
    final simulation = SpringSimulation(
      AppMotion.flipSnapSpring,
      0.0,
      1.0,
      0.0,
    );
    _doubleTapZoomController.animateWith(simulation).whenComplete(() {
      if (!mounted) return;
      targetState.handleDoubleTap(
        scale: endScale,
        doubleTapPosition: globalOrigin,
      );
      _isZoomedNotifier.value = endScale > 1.04;
      _isHighZoomNotifier.value = endScale > 1.80;
    });
  }

  Future<void> _toggleOrientationLock(AdaptivePhotoTheme theme) async {
    final currentOrientation = MediaQuery.orientationOf(context);
    final nextMode = await ViewerDisplayController.toggleOrientationLock(
      currentOrientation: currentOrientation,
    );
    if (!mounted) return;
    setState(() {
      _orientationLockMode = nextMode;
    });
    if (!_showOverlay && _showPureRotationHint) {
      _triggerPureRotationHint(duration: const Duration(milliseconds: 1800));
    }
    HapticsService.instance.trigger(HapticCue.detentSnap);
    GlassToast.show(
      context,
      switch (nextMode) {
        ViewerOrientationLockMode.unlocked => '已恢复重力自动旋转',
        ViewerOrientationLockMode.lockedPortrait => '已锁定竖屏方向',
        ViewerOrientationLockMode.lockedLandscape => '已锁定横屏方向',
      },
      theme: theme,
      icon: nextMode.isLocked
          ? Icons.screen_lock_rotation_rounded
          : Icons.screen_rotation_rounded,
    );
  }

  void _jumpToIndexFromFilmstrip(int targetIndex, {required bool immediate}) {
    final entries = _liveEntries;
    if (entries.isEmpty) return;
    final clamped = targetIndex.clamp(0, entries.length - 1);
    if (!_pageController.hasClients) {
      if (_currentIndex != clamped) {
        setState(() => _currentIndex = clamped);
      }
      return;
    }
    if (immediate || AppMotion.reduceMotionOf(context)) {
      _pageController.jumpToPage(clamped);
    } else {
      unawaited(
        _pageController.animateToPage(
          clamped,
          duration: AppMotion.quickSwitch,
          curve: AppMotion.swapCurve,
        ),
      );
    }
  }

  Future<void> _openExifDarkroomSheet(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme, {
    required bool isWideSpread,
  }) async {
    if (_darkroomSheetOpen || _isPopping) return;
    _darkroomSheetOpen = true;
    _stopLivePhotoPlayback();
    _stopViewerVoiceSession();
    try {
      final whispers = widget.interactionStore.whispersFor(entry.photo);
      final voiceNote = widget.interactionStore.voiceNoteFor(entry.photo.id);
      await showViewerExifDarkroomSheet(
        context,
        entry: entry,
        theme: theme,
        whispers: whispers,
        voiceNote: voiceNote,
        hdrActive: ViewerDisplayController.currentColorMode != 'default',
        onCalibrateTakenAt: (calibratedDateTime) async {
          final ok = widget.libraryStore.updatePhotoTakenAt(
            entry.album.albumId,
            entry.photo.id,
            calibratedDateTime.millisecondsSinceEpoch,
          );
          if (!mounted) return;
          if (ok) {
            HapticsService.instance.trigger(HapticCue.detentSnap);
            GlassToast.show(
              context,
              '已校准拍摄时间',
              theme: theme,
              icon: Icons.schedule_rounded,
            );
          }
        },
        onColorSwatchTap: (swatch) {
          if (!mounted) return;
          unawaited(
            showMemorySearchSheet(
              context,
              libraryStore: widget.libraryStore,
              interactionStore: widget.interactionStore,
              theme: theme,
              initialColorToneKey: swatch.toneKey,
              onOpenAlbum: (_) {},
              onOpenPhoto: (searchEntries, searchIndex) {
                if (!mounted || searchEntries.isEmpty) return;
                final safeTarget = searchIndex.clamp(
                  0,
                  searchEntries.length - 1,
                );
                final targetPhotoId = searchEntries[safeTarget].photo.id;
                final localIdx = _liveEntries.indexWhere(
                  (e) => e.photo.id == targetPhotoId,
                );
                if (localIdx >= 0) {
                  _jumpToIndexFromFilmstrip(localIdx, immediate: true);
                  return;
                }
                Navigator.of(context).push<void>(
                  GalleryPageRoute<void>(
                    builder: (_) => PhotoViewerPage(
                      entries: searchEntries,
                      initialIndex: safeTarget,
                      interactionStore: widget.interactionStore,
                      libraryStore: widget.libraryStore,
                      thumbnailProviders: widget.thumbnailProviders,
                      ritualsStore: widget.ritualsStore,
                    ),
                  ),
                );
              },
            ),
          );
        },
        onFlipToPostcardTap:
            (isWideSpread || _isFlipped) ? null : () => _snapFlipTo(true),
      );
    } finally {
      _darkroomSheetOpen = false;
    }
  }

  void _snapFlipTo(bool flipToBack, {double velocityY = 0.0}) {
    _stopViewerVoiceSession();
    if (flipToBack) {
      _stopLivePhotoPlayback();
      widget.interactionStore.markFlipDiscovered();
      _setSystemImmersive(false);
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
    final double target = flipToBack ? 1.0 : 0.0;
    if (AppMotion.reduceMotionOf(context)) {
      _flipController.value = target;
      return;
    }
    final double screenH = MediaQuery.sizeOf(context).height.clamp(420.0, 1400.0);
    // 向上为正翻面进度变化，向下为负翻回正面
    final double normalizedVel = (-velocityY / (screenH * 0.38)).clamp(-6.0, 6.0);
    final simulation = SpringSimulation(
      AppMotion.flipSnapSpring,
      _flipController.value.clamp(0.0, 1.0),
      target,
      normalizedVel,
    );
    _flipController.animateWith(simulation);
  }

  void _onPullResetTick() {
    if (!mounted || !_isPullResetting) return;
    final factor = _pullResetController.value;
    _pullState.value = _PullTransformState(
      _pullResetStart.offset * factor,
      1.0 + (_pullResetStart.scale - 1.0) * factor,
    );
  }

  void _cancelPullReset() {
    _pullResetGeneration += 1;
    _isPullResetting = false;
    if (_pullResetController.isAnimating) {
      _pullResetController.stop();
    }
  }

  void _recoverInterruptedGesturesIfNeeded() {
    if (_isPopping) return;
    if (!_isPullingDown &&
        !_isPullResetting &&
        (!_pullState.value.isZero || _isPullingDownNotifier.value)) {
      _springBackPull();
    }
    final double restFlip = _isFlipped ? 1.0 : 0.0;
    if (!_isDraggingFlipUp &&
        !_isDraggingFlipDown &&
        !_flipController.isAnimating &&
        (_flipController.value - restFlip).abs() > 0.001) {
      _snapFlipTo(_isFlipped);
    }
  }

  Rect? _globalRectOf(GlobalKey key, {double inflate = 0.0}) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return null;
    final topLeft = box.localToGlobal(Offset.zero);
    final rect = topLeft & box.size;
    return inflate == 0.0 ? rect : rect.inflate(inflate);
  }

  /// 背面下拉翻面安全守卫：
  /// - 录音期间严禁触发下拉翻面（避免中断底部一键留声录音）；
  /// - 已有留声波形条时，指针落在留声条区域严禁劫持横向波形拖拽 Seek 与重录/删除点击；
  /// - 指针落在底部输入操作区（含提示条/麦克风小按钮/输入框/记下按钮）时严禁劫持手势；
  /// - 其余背面区域放行进入 `_onPointerMove`（配合 `listAtTop` 守卫支持顺滑下拉翻回正面）。
  bool _canStartBackFlipDownAt(Offset globalPos) {
    if (VoiceNoteService.instance.recordStateNotifier.value.isRecording) {
      return false;
    }
    final currentPhoto = _currentPhotoOrNull();
    final bool hasActiveVoiceBar =
        currentPhoto != null &&
        widget.interactionStore.hasVoiceNote(currentPhoto.id);
    if (hasActiveVoiceBar) {
      final voiceRect = _globalRectOf(_backVoiceZoneKey, inflate: 8.0);
      if (voiceRect != null && voiceRect.contains(globalPos)) {
        return false;
      }
    }
    final inputRect = _globalRectOf(_backInputZoneKey, inflate: 8.0);
    if (inputRect != null && inputRect.contains(globalPos)) {
      return false;
    }
    return true;
  }

  void _onPointerDown(PointerDownEvent event) {
    _activePointers += 1;
    if (_activePointers == 1 && !_isPopping) {
      if (_darkroomSheetOpen || _isScrubbingFilmstrip || _isTouchingFilmstrip) {
        _trackingPointer = null;
        return;
      }
      final filmstripRect = _globalRectOf(_filmstripZoneKey, inflate: 12.0);
      if (filmstripRect != null && filmstripRect.contains(event.position)) {
        _trackingPointer = null;
        _isDraggingFlipUp = false;
        _isDraggingFlipDown = false;
        _isPullingDown = false;
        return;
      }
      if (_wideSpreadSnapshot) {
        final spreadBackRect = _globalRectOf(_wideSpreadBackKey, inflate: 2.0);
        if (spreadBackRect != null && spreadBackRect.contains(event.position)) {
          _trackingPointer = null;
          _isDraggingFlipUp = false;
          _isDraggingFlipDown = false;
          _isPullingDown = false;
          return;
        }
      }
      _cancelPullReset();
      final bool midFlip =
          _flipController.isAnimating ||
          (_flipController.value > 0.02 && _flipController.value < 0.98);
      if (midFlip) {
        _flipController.stop();
      }
      final double liveFlipVal = _flipController.value.clamp(0.0, 1.0);
      final bool effectiveOnBack = midFlip ? liveFlipVal > 0.5 : _isFlipped;
      if (effectiveOnBack && !midFlip && !_canStartBackFlipDownAt(event.position)) {
        _trackingPointer = null;
        _flipDragStartedOnBack = false;
        _isDraggingFlipUp = false;
        _isDraggingFlipDown = false;
        _isPullingDown = false;
        return;
      }
      if (!effectiveOnBack && !midFlip && _currentImageScale() > 1.04) {
        _trackingPointer = null;
        _isDraggingFlipUp = false;
        _isDraggingFlipDown = false;
        _isPullingDown = false;
        if (!_pullState.value.isZero || _isPullingDownNotifier.value) {
          _springBackPull();
        }
        return;
      }
      _trackingPointer = event.pointer;
      _pointerStartPos = event.position;
      _flipDragAnchorPos = event.position;
      _flipDragStartValue = liveFlipVal;
      _flipDragStartedOnBack = effectiveOnBack;
      _pointerInterruptedFlip = midFlip;
      _velocityTracker = VelocityTracker.withKind(event.kind)
        ..addPosition(event.timeStamp, event.position);
      _isDraggingFlipUp = false;
      _isDraggingFlipDown = false;
      _isPullingDown = false;
      _magneticSnapFired = false;
      _pinchStartedUnzoomed = false;
      _pinchMinScaleReached = 1.0;
    } else if (_activePointers == 2 && !_isFlipped && !_isPopping) {
      final bool wasPulling =
          _isPullingDown ||
          _isPullResetting ||
          !_pullState.value.isZero ||
          _isPullingDownNotifier.value;
      final bool wasDraggingFlip = _isDraggingFlipUp || _isDraggingFlipDown;
      _trackingPointer = null;
      _velocityTracker = null;
      _isDraggingFlipUp = false;
      _isDraggingFlipDown = false;
      _isPullingDown = false;
      if (wasPulling) {
        _pinchStartedUnzoomed = false;
        _pinchMinScaleReached = 1.0;
        _springBackPull();
      } else if (wasDraggingFlip) {
        _pinchStartedUnzoomed = false;
        _pinchMinScaleReached = 1.0;
        _snapFlipTo(_isFlipped);
      } else {
        _pinchStartedUnzoomed = _currentImageScale() <= 1.04;
        _pinchMinScaleReached = _currentImageScale();
      }
    } else {
      final bool wasPulling =
          _isPullingDown ||
          _isPullResetting ||
          !_pullState.value.isZero ||
          _isPullingDownNotifier.value;
      final bool wasDraggingFlip = _isDraggingFlipUp || _isDraggingFlipDown;
      _trackingPointer = null;
      _velocityTracker = null;
      _isDraggingFlipUp = false;
      _isDraggingFlipDown = false;
      _isPullingDown = false;
      if (wasPulling) {
        _springBackPull();
      }
      if (wasDraggingFlip) {
        _snapFlipTo(_isFlipped);
      }
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_flipDragStartedOnBack) {
      if (VoiceNoteService.instance.recordStateNotifier.value.isRecording) {
        return;
      }
      if (_activePointers != 1 ||
          event.pointer != _trackingPointer ||
          _pointerStartPos == null ||
          _isPopping) {
        return;
      }
      _velocityTracker?.addPosition(event.timeStamp, event.position);

      final totalDelta = event.position - _pointerStartPos!;
      if (!_isDraggingFlipDown) {
        final bool listAtTop = !_whisperScrollController.hasClients ||
            _whisperScrollController.offset <= 2.0;
        if (totalDelta.dy > 12.0 &&
            totalDelta.dy.abs() > totalDelta.dx.abs() * 1.35 &&
            listAtTop) {
          FocusManager.instance.primaryFocus?.unfocus();
          _flipDragAnchorPos = event.position;
          _flipDragStartValue = _flipController.value.clamp(0.0, 1.0);
          setState(() => _isDraggingFlipDown = true);
        } else {
          return;
        }
      }

      final screenH = MediaQuery.sizeOf(context).height.clamp(420.0, 1400.0);
      final double dragDy =
          event.position.dy - (_flipDragAnchorPos ?? _pointerStartPos!).dy;
      final nextVal =
          (_flipDragStartValue - dragDy / (screenH * 0.38)).clamp(0.0, 1.0);
      _flipController.value = nextVal;
      if (!_magneticSnapFired && _flipController.value <= 0.58) {
        _magneticSnapFired = true;
        V3HapticsBridge.trigger('magnetic_snap');
      }
      return;
    }

    if (_activePointers >= 2 && _pinchStartedUnzoomed && !_isPopping) {
      final scaleNow = _currentImageScale();
      if (scaleNow > 1.04) {
        _stopLivePhotoPlayback();
        if (!_isZoomedNotifier.value) {
          _isZoomedNotifier.value = true;
        }
      }
      if (scaleNow < _pinchMinScaleReached) {
        _pinchMinScaleReached = scaleNow;
      }
      return;
    }

    if (_activePointers != 1 ||
        event.pointer != _trackingPointer ||
        _pointerStartPos == null ||
        _isPopping ||
        _isScrubbingFilmstrip ||
        _isTouchingFilmstrip ||
        _sparkleController.isWandActive ||
        (!_isDraggingFlipUp &&
            _flipController.value <= 0.02 &&
            _currentImageScale() > 1.04)) {
      return;
    }

    _velocityTracker?.addPosition(event.timeStamp, event.position);

    final totalDelta = event.position - _pointerStartPos!;

    // 1. 下拉跟手缩回返回（全程由 ValueNotifier 局部刷新，零整页 rebuild）
    if (_isPullingDown) {
      final screenH = MediaQuery.sizeOf(context).height.clamp(420.0, 1400.0);
      final clampedDy = totalDelta.dy.clamp(0.0, screenH * 0.75);
      final nextScale = (1.0 - clampedDy / (screenH * 1.35)).clamp(0.66, 1.0);
      _pullState.value = _PullTransformState(
        Offset(totalDelta.dx * 0.45, clampedDy),
        nextScale,
      );
      return;
    }

    // 2. 上推 3D 掀卡翻面（支持翻面中途无缝顺滑反推回正，零角度跳变）
    if (_isDraggingFlipUp) {
      final screenH = MediaQuery.sizeOf(context).height.clamp(420.0, 1400.0);
      final double dragUpDy =
          (_flipDragAnchorPos ?? _pointerStartPos!).dy - event.position.dy;
      final v =
          (_flipDragStartValue + dragUpDy / (screenH * 0.38)).clamp(0.0, 1.0);
      _flipController.value = v;
      if (!_magneticSnapFired && v >= 0.42) {
        _magneticSnapFired = true;
        V3HapticsBridge.trigger('magnetic_snap');
      }
      return;
    }

    // 初次进入单向手势分流（收紧死区 18.0px + 竖横斜率比 1.85 彻底防左右翻页误触发；
    // 全屏单指上滑 100% 专属 3D 翻面，全屏单指下拉 100% 专属跟手 Hero 退出）
    if (totalDelta.dy.abs() > 18.0 &&
        totalDelta.dy.abs() > totalDelta.dx.abs() * 1.85) {
      if (totalDelta.dy > 0 &&
          !_pointerInterruptedFlip &&
          _flipController.value <= 0.02) {
        final entries = _liveEntries;
        if (entries.isNotEmpty && _currentIndex < entries.length) {
          final photoId = entries[_currentIndex].photo.id;
          widget.zoomHandle?.touchedPhotoIds.add(photoId);
          widget.hiddenSourcePhotoIdNotifier?.value = photoId;
        }
        _stopLivePhotoPlayback();
        _stopViewerVoiceSession();
        _isPullingDown = true;
        _isPullingDownNotifier.value = true;
      } else if (!_wideSpreadSnapshot) {
        _stopLivePhotoPlayback();
        _stopViewerVoiceSession();
        _flipDragAnchorPos = event.position;
        _flipDragStartValue = _flipController.value.clamp(0.0, 1.0);
        setState(() {
          _isDraggingFlipUp = true;
        });
      }
    }
  }

  void _onPointerUpOrCancel(PointerEvent event) {
    _activePointers = (_activePointers - 1).clamp(0, 10);

    // 双指捏合缩小退出判定
    if (_activePointers == 0 && _pinchStartedUnzoomed) {
      final minReached = _pinchMinScaleReached;
      _pinchStartedUnzoomed = false;
      _pinchMinScaleReached = 1.0;
      if (minReached < 0.88 && !_isFlipped && !_isPopping) {
        _velocityTracker = null;
        _exitViewerWithCurrentRect();
        return;
      }
    }

    if (event.pointer != _trackingPointer) {
      if (_activePointers == 0) {
        _recoverInterruptedGesturesIfNeeded();
      }
      return;
    }
    _trackingPointer = null;
    final Offset releaseVelocity =
        _velocityTracker?.getVelocity().pixelsPerSecond ?? Offset.zero;
    final double releaseVelocityY = releaseVelocity.dy;
    _velocityTracker = null;

    if (_isDraggingFlipDown) {
      final bool shouldFlipToFront =
          _flipController.value <= 0.58 || releaseVelocityY > 400.0;
      setState(() => _isDraggingFlipDown = false);
      _snapFlipTo(!shouldFlipToFront, velocityY: releaseVelocityY);
      return;
    }

    if (_isPullingDown) {
      final pull = _pullState.value;
      final bool shouldDismiss =
          pull.offset.dy > 84.0 || releaseVelocityY > 460.0;
      if (shouldDismiss) {
        _exitViewerWithCurrentRect(departureVelocity: releaseVelocity);
      } else {
        _springBackPull(velocityY: releaseVelocityY);
      }
      return;
    }

    if (_isDraggingFlipUp) {
      final bool shouldSnapToBack =
          _flipController.value >= 0.42 || releaseVelocityY < -400.0;
      setState(() {
        _isDraggingFlipUp = false;
      });
      _snapFlipTo(shouldSnapToBack, velocityY: releaseVelocityY);
      return;
    }

    if (_activePointers == 0) {
      _recoverInterruptedGesturesIfNeeded();
    }
  }

  void _springBackPull({double velocityY = 0.0}) {
    final startState = _pullState.value;
    final screenH = MediaQuery.sizeOf(context).height.clamp(420.0, 1400.0);
    _isPullingDown = false;
    _isPullingDownNotifier.value = false;
    _cancelPullReset();

    if (startState.isZero || AppMotion.reduceMotionOf(context)) {
      _pullState.value = _PullTransformState.zero;
      if (mounted && !_isPopping) {
        widget.hiddenSourcePhotoIdNotifier?.value = null;
      }
      return;
    }

    final double normalizedVel =
        (velocityY / math.max(140.0, startState.offset.dy.abs() + screenH * 0.25))
            .clamp(-4.0, 4.0);

    _pullResetStart = startState;
    _isPullResetting = true;
    final int generation = _pullResetGeneration;
    _pullResetController.value = 1.0;

    final simulation = SpringSimulation(
      AppMotion.pullBackSpring,
      1.0,
      0.0,
      normalizedVel,
    );
    _pullResetController.animateWith(simulation).then<void>((_) {
      if (!mounted || _pullResetGeneration != generation) return;
      _isPullResetting = false;
      _pullState.value = _PullTransformState.zero;
      if (!_isPopping) {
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
      _setPureMode(_showOverlay);
      return;
    }
    final imageRect = _currentDisplayImageRect(currentPhoto);
    if (!imageRect.contains(details.globalPosition)) {
      if (!_showOverlay) {
        // 纯净模式下轻点空白区退出纯净模式并恢复系统栏与顶底覆层
        _setPureMode(false);
      } else {
        // 非纯净模式下轻点照片外上下留白区快速返回相册
        _exitViewerWithCurrentRect();
      }
    } else {
      // 轻点照片本体丝滑切换纯净模式（隐藏/恢复顶底栏 + 系统栏沉浸切换）
      _setPureMode(_showOverlay);
    }
  }

  void _exitViewerWithCurrentRect({Offset? departureVelocity}) {
    if (_isFlipped) {
      _snapFlipTo(false);
      return;
    }
    if (_isPopping) return;
    _stopLivePhotoPlayback();
    _stopViewerVoiceSession();
    _restoreSystemUi();
    _cancelPullReset();

    final entries = _liveEntries;
    if (entries.isNotEmpty && _currentIndex < entries.length) {
      final activePhoto = entries[_currentIndex].photo;
      _syncZoomHandle(_currentIndex);
      if (widget.zoomHandle != null) {
        widget.zoomHandle!.departureVisualRect =
            _currentDisplayImageRect(activePhoto);
        widget.zoomHandle!.departureVelocity = departureVelocity;
      }
      if (!AppMotion.reduceMotionOf(context)) {
        widget.zoomHandle?.touchedPhotoIds.add(activePhoto.id);
        widget.hiddenSourcePhotoIdNotifier?.value = activePhoto.id;
      } else {
        widget.hiddenSourcePhotoIdNotifier?.value = null;
      }
    } else {
      widget.hiddenSourcePhotoIdNotifier?.value = null;
    }

    setState(() {
      _isPopping = true;
      _isPullingDown = false;
    });
    _isPullingDownNotifier.value = false;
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
    final options = _authorOptions();
    final effectiveAuthor = _resolvedActiveAuthor(options);
    widget.interactionStore.addWhisper(
      photoId: currentPhoto.id,
      author: effectiveAuthor,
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
    await showGalleryModalSheet<void>(
      context: context,
      theme: theme,
      maxHeightFactor: 0.85,
      contentPadding: const EdgeInsets.fromLTRB(8, 0, 8, 10),
      builder: (sheetContext) {
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
                  ViewerSheetActionTile(
                    key: const Key('viewer_exif_darkroom_tile'),
                    icon: Icons.tune_rounded,
                    label: '照片暗房参数与主色调',
                    theme: theme,
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      unawaited(
                        _openExifDarkroomSheet(
                          entry,
                          theme,
                          isWideSpread: _wideSpreadSnapshot,
                        ),
                      );
                    },
                  ),
                  ViewerSheetActionTile(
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
                  ViewerSheetActionTile(
                    key: const Key('viewer_time_frame_tile'),
                    icon: Icons.camera_enhance_outlined,
                    label: '以此图跨时空同框',
                    theme: theme,
                    onTap: () async {
                      if (ModalRoute.of(sheetContext)?.isCurrent != true) {
                        return;
                      }
                      Navigator.of(sheetContext).pop();
                      _stopLivePhotoPlayback(
                        clearAutoPlayMark: true,
                        resetAnimatedImagePause: true,
                      );
                      _stopViewerVoiceSession();
                      await openTimeFrameCameraPage(
                        context,
                        theme: theme,
                        libraryStore: widget.libraryStore,
                        initialReferencePhoto: entry.photo,
                        initialTargetAlbumId: entry.album.albumId,
                      );
                    },
                  ),
                  ViewerSheetActionTile(
                    key: const Key('viewer_light_bucket_tile'),
                    icon: Icons.checklist_rounded,
                    label: '点亮恋爱小事',
                    theme: theme,
                    onTap: () async {
                      if (ModalRoute.of(sheetContext)?.isCurrent != true) {
                        return;
                      }
                      Navigator.of(sheetContext).pop();
                      _stopLivePhotoPlayback(
                        clearAutoPlayMark: true,
                        resetAnimatedImagePause: true,
                      );
                      _stopViewerVoiceSession();
                      final RitualsStore? externalStore = widget.ritualsStore;
                      final RitualsStore store =
                          externalStore ?? RitualsStore();
                      try {
                        await showBucketQuickLightSheet(
                          context,
                          theme: theme,
                          libraryStore: widget.libraryStore,
                          ritualsStore: store,
                          entry: entry,
                        );
                      } finally {
                        if (externalStore == null) {
                          unawaited(
                            Future<void>.delayed(
                              const Duration(milliseconds: 500),
                              store.dispose,
                            ),
                          );
                        }
                      }
                    },
                  ),
                  ViewerSheetActionTile(
                    icon: Icons.edit_note_rounded,
                    label: '编辑心情短句与地点',
                    theme: theme,
                    onTap: () async {
                      Navigator.of(sheetContext).pop();
                      if (widget.onRequestEditPhoto != null) {
                        await widget.onRequestEditPhoto!(context, entry);
                      } else {
                        await showEditPhotoMetaDialog(
                          context,
                          libraryStore: widget.libraryStore,
                          entry: entry,
                          theme: theme,
                        );
                      }
                    },
                  ),
                  ViewerSheetActionTile(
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
                    ViewerSheetActionTile(
                      icon: Icons.drive_file_move_outlined,
                      label: '移动到其他相册',
                      theme: theme,
                      onTap: () async {
                        if (ModalRoute.of(sheetContext)?.isCurrent != true) {
                          return;
                        }
                        Navigator.of(sheetContext).pop();
                        _stopLivePhotoPlayback(
                          clearAutoPlayMark: true,
                          resetAnimatedImagePause: true,
                        );
                        _stopViewerVoiceSession();
                        await widget.onRequestMovePhoto!(context, entry);
                        if (!mounted) return;
                        _reconcileEntriesAfterMutation();
                      },
                    ),
                  ViewerSheetActionTile(
                    key: const Key('viewer_move_to_vault_tile'),
                    icon: Icons.lock_outline_rounded,
                    label: '移入隐私暗室',
                    theme: theme,
                    onTap: () async {
                      if (ModalRoute.of(sheetContext)?.isCurrent != true) {
                        return;
                      }
                      Navigator.of(sheetContext).pop();
                      await _movePhotoToVault(entry, theme);
                    },
                  ),
                  ViewerSheetActionTile(
                    icon: Icons.delete_outline_rounded,
                    label: '删除这张照片',
                    theme: theme,
                    isDestructive: true,
                    onTap: () async {
                      if (ModalRoute.of(sheetContext)?.isCurrent != true) {
                        return;
                      }
                      Navigator.of(sheetContext).pop();
                      await _softDeleteCurrentPhoto(entry, theme);
                    },
                  ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _movePhotoToVault(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme,
  ) async {
    if (_deletingPhoto || _isTrashBusy) return;
    _stopLivePhotoPlayback(
      clearAutoPlayMark: true,
      resetAnimatedImagePause: true,
    );
    _stopViewerVoiceSession();
    final vaultStore = VaultScope.readMaybeOf(context);
    if (vaultStore == null) {
      GlassToast.show(
        context,
        '当前环境暂未启用隐私暗室',
        theme: theme,
        icon: Icons.lock_outline_rounded,
      );
      return;
    }
    if (!vaultStore.isUnlocked) {
      V3HapticsBridge.trigger('light_tap');
      await Navigator.of(context).push<bool>(
        GalleryPageRoute<bool>(
          builder: (_) => VaultGatePage(
            libraryStore: widget.libraryStore,
            interactionStore: widget.interactionStore,
            vaultStore: vaultStore,
            popOnUnlock: true,
          ),
        ),
      );
      if (!mounted || !vaultStore.isUnlocked) return;
    }
    _deletingPhoto = true;
    try {
      final result = await vaultStore.movePhotosToVaultDetailed(
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
        sourceAlbumId: entry.album.albumId,
        photoIds: <String>[entry.photo.id],
      );
      if (!mounted) return;
      if (result.isFailed) {
        final errorText =
            (result.errorCode != null && result.errorCode!.trim().isNotEmpty)
            ? DiagnosticLogService.describeStructuredError(result.errorCode)
            : (result.message.trim().isNotEmpty
                  ? result.message.trim()
                  : '移入隐私暗室失败，请稍后重试');
        GlassToast.show(
          context,
          errorText,
          theme: theme,
          icon: Icons.lock_outline_rounded,
        );
        return;
      }
      if (result.isCompleted && result.count == 0) {
        GlassToast.show(
          context,
          '仅支持将本机导入的照片移入隐私暗室',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      if (result.isInProgress) {
        V3HapticsBridge.trigger('light_tap');
        GlassToast.show(
          context,
          '迁移尚在处理，将在重试或解锁后自动完成',
          theme: theme,
          icon: Icons.hourglass_top_rounded,
          duration: const Duration(milliseconds: 2400),
        );
      } else {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          '已移入隐私暗室',
          theme: theme,
          icon: Icons.lock_rounded,
        );
      }
      _reconcileEntriesAfterMutation();
    } on VaultException catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        error.code == 'busy'
            ? '暗室操作正在进行，请稍候'
            : DiagnosticLogService.describeStructuredError(error.code),
        theme: theme,
        icon: Icons.lock_outline_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      final last = vaultStore.lastTransferResult;
      final errorText =
          (last?.errorCode != null && last!.errorCode!.trim().isNotEmpty)
          ? DiagnosticLogService.describeStructuredError(last.errorCode)
          : (last != null && last.message.trim().isNotEmpty
                ? last.message.trim()
                : '移入隐私暗室未完成，原照片已完整保留');
      GlassToast.show(
        context,
        errorText,
        theme: theme,
        icon: Icons.lock_outline_rounded,
      );
    } finally {
      _deletingPhoto = false;
      if (mounted && _liveEntries.isEmpty && !_isPopping) {
        _reconcileEntriesAfterMutation();
      }
    }
  }

  String _describeTrashFailure(Object error, {required String fallback}) {
    if (error is AlbumDeletionException) {
      if (error.message != null && error.message!.trim().isNotEmpty) {
        return error.message!.trim();
      }
      final cause = error.cause;
      if (cause is String && cause.trim().isNotEmpty) {
        return DiagnosticLogService.describeStructuredError(cause);
      }
      if (cause is StorageFreezeException &&
          cause.errorCode != null &&
          cause.errorCode!.trim().isNotEmpty) {
        return DiagnosticLogService.describeStructuredError(cause.errorCode);
      }
      return error.displayMessage;
    }
    if (error is StorageFreezeException &&
        error.errorCode != null &&
        error.errorCode!.trim().isNotEmpty) {
      return DiagnosticLogService.describeStructuredError(error.errorCode);
    }
    return fallback;
  }

  Future<void> _softDeleteCurrentPhoto(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme,
  ) async {
    if (_isTrashBusy || _deletingPhoto) return;
    _isTrashBusy = true;
    _deletingPhoto = true;
    _stopLivePhotoPlayback(
      clearAutoPlayMark: true,
      resetAnimatedImagePause: true,
    );
    _stopViewerVoiceSession();
    try {
      final batchId = await widget.libraryStore.softDeletePhotos(
        albumId: entry.album.albumId,
        photoIds: <String>[entry.photo.id],
      );
      if (!mounted) return;
      if (batchId == null) {
        GlassToast.show(
          context,
          '照片列表已变化，请稍后重试',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      V3HapticsBridge.trigger('glass_switch');
      _showTrashUndoBar(
        hostContext: context,
        theme: theme,
        message: '已移入 30 天回收站',
        batchId: batchId,
      );
      _reconcileEntriesAfterMutation();
    } catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        _describeTrashFailure(
          error,
          fallback: '移入回收站失败，原照片已保留，请重试',
        ),
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      _deletingPhoto = false;
      _isTrashBusy = false;
      if (mounted && _liveEntries.isEmpty && !_isPopping) {
        _reconcileEntriesAfterMutation();
      }
    }
  }

  void _showTrashUndoBar({
    required BuildContext hostContext,
    required AdaptivePhotoTheme theme,
    required String message,
    required String batchId,
  }) {
    if (!hostContext.mounted) return;
    var undoRunning = false;
    final store = widget.libraryStore;
    GlassToast.show(
      hostContext,
      message,
      theme: theme,
      icon: Icons.delete_outline_rounded,
      duration: const Duration(seconds: 5),
      toastKey: const Key('trash_undo_snackbar'),
      actionKey: const Key('trash_undo_action_btn'),
      actionLabel: '撤销',
      showProgressBar: true,
      onAction: () {
        if (undoRunning) return;
        undoRunning = true;
        V3HapticsBridge.trigger('light_tap');
        unawaited(() async {
          try {
            final restored = await store.restoreTrashBatch(batchId);
            if (restored > 0) {
              V3HapticsBridge.trigger('heart_bloom');
            }
          } catch (error) {
            if (hostContext.mounted) {
              GlassToast.show(
                hostContext,
                _describeTrashFailure(
                  error,
                  fallback: '撤销恢复失败，请稍后重试或前往回收站恢复',
                ),
                theme: theme,
                icon: Icons.error_outline_rounded,
                duration: const Duration(seconds: 4),
              );
            }
          } finally {
            undoRunning = false;
          }
        }());
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final double devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    final reduceMotion = AppMotion.reduceMotionOf(context);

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
            if (!_isPopping && !_deletingPhoto) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted &&
                    !_isPopping &&
                    !_deletingPhoto &&
                    _liveEntries.isEmpty) {
                  _reconcileEntriesAfterMutation();
                }
              });
            }
            return const SizedBox.shrink();
          }
          final safeIdx = _currentIndex.clamp(0, entries.length - 1);
          if (safeIdx != _currentIndex) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _liveEntries.isNotEmpty) {
                _reconcileEntriesAfterMutation();
              }
            });
          }
          final currentEntry = entries[safeIdx];
          final currentPhoto = currentEntry.photo;
          final previousPhotoId = _lastActivePhotoId;
          if (previousPhotoId != null && previousPhotoId != currentPhoto.id) {
            final bool removedFromEntries = !entries.any(
              (e) => e.photo.id == previousPhotoId,
            );
            _lastActivePhotoId = currentPhoto.id;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              final latestEntries = _liveEntries;
              if (latestEntries.isEmpty) return;
              final aliveIds = latestEntries.map((e) => e.photo.id).toSet();
              _gestureKeys.removeWhere((id, _) => !aliveIds.contains(id));
              if (removedFromEntries) {
                _whisperController.clear();
              }
              _isZoomedNotifier.value = _currentImageScale() > 1.04;
              _syncZoomHandle(_currentIndex.clamp(0, latestEntries.length - 1));
              _syncCurrentVoicePlaying();
            });
          } else {
            _lastActivePhotoId = currentPhoto.id;
          }
          final activeMotionPhotoId = _motionState.value.photoId;
          if (activeMotionPhotoId != null &&
              activeMotionPhotoId != currentPhoto.id) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              if (_motionState.value.photoId != null &&
                  _motionState.value.photoId != _currentPhotoOrNull()?.id) {
                _stopLivePhotoPlayback(
                  clearAutoPlayMark: true,
                  resetAnimatedImagePause: true,
                );
              }
            });
          }
          final whispers = widget.interactionStore.whispersFor(currentPhoto);
          final bool baseOverlayVisible =
              (_showOverlay &&
                  !_isPopping &&
                  !_isDraggingFlipUp &&
                  !_isDraggingFlipDown) ||
              (_isFlipped && !_isDraggingFlipDown);
          final String indexText =
              '${(safeIdx + 1).toString().padLeft(2, '0')} / ${entries.length.toString().padLeft(2, '0')}';

          final AdaptivePhotoTheme theme = _resolveViewerTheme(currentPhoto);
          final bool isWideSpread = screenSize.width >= 600.0;
          _wideSpreadSnapshot = isWideSpread;
          final double spreadRightWidth = (screenSize.width * 0.38).clamp(
            288.0,
            396.0,
          );
          final bool showSpreadSidePane =
              isWideSpread && _showOverlay && !_isPopping;
          _frontStageWidth = showSpreadSidePane
              ? (screenSize.width - spreadRightWidth)
              : screenSize.width;
          if (isWideSpread && _isFlipped) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || !_isFlipped) return;
              _flipController.value = 0.0;
              setState(() {
                _isFlipped = false;
              });
            });
          }

          Widget buildBackPostcard({bool embeddedSpreadMode = false}) {
            return RepaintBoundary(
              child: Builder(
                builder: (backCtx) {
                  final media = MediaQuery.of(backCtx);
                  final double keyboardBottom = media.viewInsets.bottom;
                  // 始终保持固定不变的 MediaQuery -> Padding -> FloatingCrystalPostcard 树拓扑，
                  // 防止键盘拉起时根节点类型切换触发 TextField 销毁重建导致输入法秒关。
                  final authorOptions = _authorOptions();
                  final effectiveAuthor = _resolvedActiveAuthor(authorOptions);
                  return MediaQuery(
                    data: keyboardBottom > 0
                        ? media.removePadding(removeBottom: true)
                        : media,
                    child: Padding(
                      padding: EdgeInsets.only(bottom: keyboardBottom),
                      child: FloatingCrystalPostcard(
                        photo: currentPhoto,
                        whispers: whispers,
                        activeAuthor: effectiveAuthor,
                        authorOptions: authorOptions,
                        theme: theme,
                        tilt: Offset.zero,
                        textController: _whisperController,
                        focusNode: _whisperFocusNode,
                        scrollController: _whisperScrollController,
                        disableListScroll:
                            !embeddedSpreadMode && _isDraggingFlipDown,
                        embeddedSpreadMode: embeddedSpreadMode,
                        onAuthorChanged: (author) {
                          V3HapticsBridge.trigger('glass_switch');
                          setState(() => _activeAuthor = author);
                        },
                        onSubmit: () => _submitWhisper(currentPhoto),
                        onFlipBack: () => _snapFlipTo(false),
                        onDarkroomInfoTap: () => unawaited(
                          _openExifDarkroomSheet(
                            currentEntry,
                            theme,
                            isWideSpread: isWideSpread,
                          ),
                        ),
                        onExportPostcard: () => showPostcardExportSheet(
                          context,
                          entry: currentEntry,
                          libraryStore: widget.libraryStore,
                          interactionStore: widget.interactionStore,
                          theme: theme,
                        ),
                        voiceNote: widget.interactionStore.voiceNoteFor(
                          currentPhoto.id,
                        ),
                        voiceTargetKey: _voiceTargetKeyFor(currentPhoto.id),
                        onVoiceNoteSaved: (saved) =>
                            _handleSavePhotoVoiceNote(currentPhoto, saved),
                        onVoiceNoteDeleted: () =>
                            _handleDeletePhotoVoiceNote(currentPhoto),
                        cardContainerKey: _backCardKey,
                        topHandleZoneKey: _backTopHandleKey,
                        voiceBarZoneKey: _backVoiceZoneKey,
                        inputBarZoneKey: _backInputZoneKey,
                      ),
                    ),
                  );
                },
              ),
            );
          }

          // 常驻保活正面 PageView 子树，避免翻至背面卸载后再切回正面时
          // ScrollPosition 误按旧 initialPage 复位跳回最初打开的那一张。
          final Widget frontPhotoLayer = _buildFrontPhotoPageView(
            screenSize,
            devicePixelRatio,
            reduceMotion,
            entries,
            currentPhoto,
            theme,
          );
          Widget? cachedBackCard;

          final Widget viewerCardLayer = reduceMotion
              ? Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    Visibility(
                      visible: isWideSpread || !_isFlipped,
                      maintainState: true,
                      maintainAnimation: true,
                      maintainSize: true,
                      child: KeyedSubtree(
                        key: const ValueKey<String>('viewer_front_reduced'),
                        child: frontPhotoLayer,
                      ),
                    ),
                    if (!isWideSpread)
                      AnimatedSwitcher(
                        duration: AppMotion.reducedMotionFade,
                        child: _isFlipped
                            ? KeyedSubtree(
                                key: const ValueKey<String>(
                                  'viewer_back_reduced',
                                ),
                                child: buildBackPostcard(),
                              )
                            : const SizedBox.shrink(
                                key: ValueKey<String>(
                                  'viewer_back_reduced_empty',
                                ),
                              ),
                      ),
                  ],
                )
              : AnimatedBuilder(
                  animation: _flipController,
                  child: frontPhotoLayer,
                  builder: (context, frontChild) {
                    final rawV = isWideSpread ? 0.0 : _flipController.value;
                    final v = rawV.clamp(0.0, 1.0);
                    final angleX = -rawV * math.pi;
                    final angleY = math.sin(v * math.pi) * 0.08;
                    final scale = 1.0 - 0.10 * math.sin(math.pi * v);
                    final showBack = !isWideSpread && rawV > 0.5;

                    final matrix = Matrix4.identity()
                      ..setEntry(3, 2, 0.0011)
                      ..scaleByDouble(scale, scale, 1.0, 1.0)
                      ..rotateX(angleX)
                      ..rotateY(angleY);

                    return Transform(
                      transform: matrix,
                      alignment: Alignment.center,
                      child: Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          Visibility(
                            visible: !showBack,
                            maintainState: true,
                            maintainAnimation: true,
                            maintainSize: true,
                            child: Stack(
                              fit: StackFit.expand,
                              children: <Widget>[
                                frontChild!,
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
                                                alpha:
                                                    0.24 *
                                                    math.sin(v * math.pi),
                                              ),
                                              theme.accent.withValues(
                                                alpha:
                                                    0.16 *
                                                    math.sin(v * math.pi),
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
                          ),
                          if (showBack)
                            cachedBackCard ??= Transform(
                              alignment: Alignment.center,
                              transform: Matrix4.rotationX(math.pi),
                              child: buildBackPostcard(),
                            ),
                        ],
                      ),
                    );
                  },
                );

          final Widget mainStageStack = Stack(
            fit: StackFit.expand,
            children: <Widget>[
              // 零重影转场协调：当路由正在做单图层展开/归位时隐藏内部主图
              ValueListenableBuilder<bool>(
                valueListenable:
                    widget.hideViewerPhotoNotifier ?? _neverHideFallback,
                builder: (context, hideMainPhoto, child) {
                  return Visibility(
                    visible: reduceMotion || !hideMainPhoto,
                    maintainState: true,
                    maintainAnimation: true,
                    maintainSize: true,
                    child: child!,
                  );
                },
                child: ValueListenableBuilder<_PullTransformState>(
                  valueListenable: _pullState,
                  builder: (context, pull, child) {
                    return Transform.translate(
                      offset: pull.offset,
                      child: Transform.scale(
                        scale: pull.scale,
                        child: child,
                      ),
                    );
                  },
                  child: viewerCardLayer,
                ),
              ),

              // 顶部极净透明返回、页码、暗房参数与更多管理菜单
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: ValueListenableBuilder<bool>(
                  valueListenable: _isPullingDownNotifier,
                  builder: (context, isPulling, _) {
                    return ViewerTopOverlayBar(
                      visible: baseOverlayVisible && !isPulling,
                      isFlipped: !isWideSpread && _isFlipped,
                      indexText: indexText,
                      theme: theme,
                      onBackTap: _exitViewerWithCurrentRect,
                      onDarkroomInfoTap: () => unawaited(
                        _openExifDarkroomSheet(
                          currentEntry,
                          theme,
                          isWideSpread: isWideSpread,
                        ),
                      ),
                      onMoreTap: () => _openMoreActions(currentEntry, theme),
                    );
                  },
                ),
              ),

              // 正面底部：时光对比胶囊 + 120Hz 实体胶片微缩条 + 底部信息岛
              if (isWideSpread || !_isFlipped)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _isPullingDownNotifier,
                    builder: (context, isPulling, _) {
                      final bool overlayVisible =
                          baseOverlayVisible && !isPulling;
                      final PhotoItem? pairedOrigin =
                          _resolvePublicPairedOrigin(currentPhoto);
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (pairedOrigin != null)
                            IgnorePointer(
                              ignoring: !overlayVisible,
                              child: AnimatedOpacity(
                                opacity: overlayVisible ? 1.0 : 0.0,
                                duration: reduceMotion
                                    ? Duration.zero
                                    : const Duration(milliseconds: 180),
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    0,
                                    16,
                                    8,
                                  ),
                                  child: _buildTimeCurtainPill(
                                    theme: theme,
                                    currentPhoto: currentPhoto,
                                    originPhoto: pairedOrigin,
                                  ),
                                ),
                              ),
                            ),
                          if (entries.length > 1)
                            KeyedSubtree(
                              key: _filmstripZoneKey,
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: ViewerFilmstripScrubber(
                                  key: const Key('viewer_filmstrip_scrubber'),
                                  entries: entries,
                                  currentIndex: safeIdx,
                                  theme: theme,
                                  visible: overlayVisible,
                                  pageListenable: _pageController,
                                  pageReader: () {
                                    if (_pageController.positions.length == 1 &&
                                        _pageController.position.haveDimensions) {
                                      return _pageController.page ??
                                          safeIdx.toDouble();
                                    }
                                    return safeIdx.toDouble();
                                  },
                                  onSelectIndex: (targetIdx, {required immediate}) {
                                    _jumpToIndexFromFilmstrip(
                                      targetIdx,
                                      immediate: immediate,
                                    );
                                  },
                                  onScrubStateChanged: (scrubbing) {
                                    _isScrubbingFilmstrip = scrubbing;
                                    if (scrubbing) {
                                      _stopLivePhotoPlayback();
                                      _stopViewerVoiceSession();
                                    }
                                  },
                                  onPointerTouchChanged: (touching) {
                                    _isTouchingFilmstrip = touching;
                                  },
                                ),
                              ),
                            ),
                          ValueListenableBuilder<bool>(
                            valueListenable: _isCurrentVoicePlayingNotifier,
                            builder: (context, isVoicePlaying, _) {
                              final photoVoice = widget.interactionStore
                                  .voiceNoteFor(currentPhoto.id);
                              return ViewerBottomOverlayBar(
                                visible: overlayVisible,
                                photo: currentPhoto,
                                whisperCount: whispers.length,
                                extraHeartListenable: widget.interactionStore
                                    .extraHeartListenableFor(currentPhoto.id),
                                heartButtonKey: _heartButtonKey,
                                theme: theme,
                                flipHintAnimation: _peekController,
                                hasVoiceNote: photoVoice != null,
                                isVoicePlaying:
                                    photoVoice != null && isVoicePlaying,
                                showFlipHint: true,
                                onInfoCardTap: () => unawaited(
                                  _openExifDarkroomSheet(
                                    currentEntry,
                                    theme,
                                    isWideSpread: isWideSpread,
                                  ),
                                ),
                                onVoiceTap: photoVoice == null
                                    ? null
                                    : () => _toggleCurrentPhotoVoice(
                                        currentPhoto,
                                      ),
                                onHeartTap: () =>
                                    _triggerHeartSparkle(currentPhoto),
                                onFlipToBackTap: isWideSpread
                                    ? () => unawaited(
                                        _openExifDarkroomSheet(
                                          currentEntry,
                                          theme,
                                          isWideSpread: isWideSpread,
                                        ),
                                      )
                                    : () => _snapFlipTo(true),
                              );
                            },
                          ),
                        ],
                      );
                    },
                  ),
                ),

              // 右上角「自动旋转 / 锁定方向」小胶囊：
              // - 仅在非纯净看图态可见，或在纯净态旋转瞬间短暂浮现 2.5s 自动淡出；
              // - 静态纯净模式彻底隐藏，确保 100% 满屏只有照片本身。
              if ((isWideSpread || !_isFlipped) &&
                  !_isPopping &&
                  (baseOverlayVisible || (!_showOverlay && _showPureRotationHint)))
                Positioned(
                  top:
                      MediaQuery.paddingOf(context).top +
                      (baseOverlayVisible ? 54.0 : 10.0),
                  right: 12,
                  child: RepaintBoundary(
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _isPullingDownNotifier,
                      builder: (context, isPulling, _) {
                        if (isPulling ||
                            _isDraggingFlipUp ||
                            _isDraggingFlipDown) {
                          return const SizedBox.shrink();
                        }
                        return ViewerOrientationLockPill(
                          key: const Key('viewer_orientation_lock_pill'),
                          buttonKey: const Key('viewer_orientation_lock_btn'),
                          lockMode: _orientationLockMode,
                          theme: theme,
                          onTap: () => unawaited(_toggleOrientationLock(theme)),
                        );
                      },
                    ),
                  ),
                ),

              // 真·绝对纯净模式：静止态屏幕零黑圆点、零外阴影；
              // 仅在实际播放实况或播放留声的瞬间，底部柔和居中浮现极简细线 LIVE 或 3 根动态声波，停播即归零。
              if ((isWideSpread || !_isFlipped) &&
                  !_showOverlay &&
                  !_isPopping)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom:
                      math.max(MediaQuery.paddingOf(context).bottom, 16.0) +
                      12.0,
                  child: Center(
                    child: RepaintBoundary(
                      child: ValueListenableBuilder<bool>(
                        valueListenable: _isPullingDownNotifier,
                        builder: (context, isPulling, _) {
                          if (isPulling ||
                              _isDraggingFlipUp ||
                              _isDraggingFlipDown) {
                            return const SizedBox.shrink();
                          }
                          return ListenableBuilder(
                            listenable: Listenable.merge(<Listenable>[
                              _motionState,
                              _isCurrentVoicePlayingNotifier,
                            ]),
                            builder: (context, _) {
                              final motion = _motionState.value;
                              final bool isLiveActive =
                                  currentPhoto.isMotion &&
                                  motion.isLivePlaying &&
                                  motion.photoId == currentPhoto.id;
                              final bool isVoiceActive =
                                  widget.interactionStore.hasVoiceNote(
                                    currentPhoto.id,
                                  ) &&
                                  _isCurrentVoicePlayingNotifier.value;
                              return ViewerPurePlaybackIndicator(
                                theme: theme,
                                isLivePlaying: isLiveActive,
                                isVoicePlaying: isVoiceActive,
                                onStopVoiceTap: () {
                                  V3HapticsBridge.trigger('light_tap');
                                  unawaited(
                                    _toggleCurrentPhotoVoice(currentPhoto),
                                  );
                                },
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ),
                ),
            ],
          );

          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness: theme.statusBarIconBrightness,
              systemNavigationBarColor: theme.canvasBase,
              systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                // 自适应流光背景（独立底层隔离 + 随滑图插值 + 局部下拉淡出，零前景整页重建）
                Positioned.fill(
                  child: RepaintBoundary(
                    child: ValueListenableBuilder<_PullTransformState>(
                      valueListenable: _pullState,
                      builder: (context, pull, bgChild) {
                        final double pullFade = pull.offset.dy <= 0.5
                            ? 1.0
                            : (1.0 - pull.offset.dy / (screenSize.height * 0.45))
                                .clamp(0.0, 1.0);
                        return FadeTransition(
                          opacity: AlwaysStoppedAnimation<double>(pullFade),
                          child: bgChild,
                        );
                      },
                      child: AnimatedBuilder(
                        animation: _pageController,
                        builder: (context, _) {
                          final double livePage =
                              (_pageController.positions.length == 1 &&
                                  _pageController.position.haveDimensions)
                              ? (_pageController.page ?? safeIdx.toDouble())
                              : safeIdx.toDouble();
                          final int firstIdx =
                              livePage.floor().clamp(0, entries.length - 1);
                          final int nextIdx =
                              livePage.ceil().clamp(0, entries.length - 1);
                          final double frac = (livePage - firstIdx).clamp(0.0, 1.0);
                          final AdaptivePhotoTheme liveBgTheme = firstIdx == nextIdx
                              ? _resolveViewerTheme(entries[firstIdx].photo)
                              : AdaptivePhotoTheme.lerp(
                                  _resolveViewerTheme(entries[firstIdx].photo),
                                  _resolveViewerTheme(entries[nextIdx].photo),
                                  frac,
                                );
                          return SilkShaderCanvas(
                            theme: liveBgTheme,
                            animate: false,
                            tiltListenable:
                                reduceMotion ? null : TiltSensorService.instance.tilt,
                            tyndallIntensity: _isFlipped ? 0.56 : 0.42,
                          );
                        },
                      ),
                    ),
                  ),
                ),

              Listener(
                onPointerDown: _onPointerDown,
                onPointerMove: _onPointerMove,
                onPointerUp: _onPointerUpOrCancel,
                onPointerCancel: _onPointerUpOrCancel,
                child: Scaffold(
                  backgroundColor: Colors.transparent,
                  resizeToAvoidBottomInset: false,
                  body: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      // 恒定单槽位 Row 拓扑：横竖屏或折叠屏展开/合盖切换时，
                      // mainStageStack 永不卸载重挂，彻底避免 ExtendedPageController 多客户端异常与丢页码。
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Expanded(child: mainStageStack),
                          if (showSpreadSidePane)
                            SizedBox(
                              key: _wideSpreadBackKey,
                              width: spreadRightWidth,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  border: Border(
                                    left: BorderSide(
                                      color: theme.cardBorderColor,
                                      width: theme.cardBorderWidth,
                                    ),
                                  ),
                                ),
                                child: buildBackPostcard(
                                  embeddedSpreadMode: true,
                                ),
                              ),
                            ),
                          if (isWideSpread)
                            const SizedBox.shrink(
                              key: Key('viewer_wide_spread_layout'),
                            ),
                        ],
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
            ),
          );
        },
      ),
    );
  }

  /// 仅在公开活跃相册中查找配对原图（按库版本缓存），天然排除回收站与隐私暗室照片。
  PhotoItem? _resolvePublicPairedOrigin(PhotoItem photo) {
    final String? originId = photo.pairedOriginPhotoId?.trim();
    if (originId == null || originId.isEmpty || originId == photo.id) {
      return null;
    }
    final int libRev = widget.libraryStore.libraryRevision;
    if (_pairedOriginLibraryRev == libRev &&
        _pairedOriginPhotoId == photo.id &&
        _pairedOriginTargetId == originId) {
      return _cachedPairedOrigin;
    }
    PhotoItem? found;
    for (final candidate in widget.libraryStore.orderedPhotoEntries) {
      if (candidate.photo.id == originId) {
        found = candidate.photo;
        break;
      }
    }
    _pairedOriginLibraryRev = libRev;
    _pairedOriginPhotoId = photo.id;
    _pairedOriginTargetId = originId;
    _cachedPairedOrigin = found;
    return found;
  }

  Widget _buildTimeCurtainPill({
    required AdaptivePhotoTheme theme,
    required PhotoItem currentPhoto,
    required PhotoItem originPhoto,
  }) {
    final Color shadowInk = theme.pack.opticalShadowInk;
    return Semantics(
      button: true,
      label: '拉开时光对比',
      child: GestureDetector(
        key: const Key('viewer_time_curtain_pill'),
        behavior: HitTestBehavior.opaque,
        onTap: () async {
          V3HapticsBridge.trigger('light_tap');
          _stopLivePhotoPlayback(
            clearAutoPlayMark: true,
            resetAnimatedImagePause: true,
          );
          _stopViewerVoiceSession();
          await openTimeCurtainComparePage(
            context,
            theme: theme,
            currentPhoto: currentPhoto,
            originPhoto: originPhoto,
          );
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: theme.paperFrameBg.withValues(
              alpha: theme.isLight ? 0.94 : 0.90,
            ),
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: shadowInk.withValues(
                  alpha: theme.isLight ? 0.08 : 0.28,
                ),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.compare_rounded,
                size: 15,
                color: theme.accent,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  '拉开时光对比',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.captionLightStyle.copyWith(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w600,
                    color: theme.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 3),
              Icon(
                Icons.chevron_right_rounded,
                size: 15,
                color: theme.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFrontPhotoPageView(
    Size screenSize,
    double devicePixelRatio,
    bool reduceMotion,
    List<LibraryPhotoEntry> entries,
    PhotoItem currentPhoto,
    AdaptivePhotoTheme theme,
  ) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTapUp: (details) => _handleSurfaceTapUp(details, currentPhoto),
      onDoubleTapDown: (details) => _doubleTapGlobalPos = details.globalPosition,
      onDoubleTap: () => _handleDoubleTap(
        null,
        _doubleTapGlobalPos ?? MediaQuery.sizeOf(context).center(Offset.zero),
        currentPhoto,
      ),
      onLongPressStart: (details) =>
          _handleLongPressStart(details, currentPhoto),
      onLongPressMoveUpdate: _handleLongPressMove,
      onLongPressEnd: (_) => _handleLongPressEnd(),
      onLongPressCancel: _handleLongPressEnd,
      child: NotificationListener<ScrollEndNotification>(
        onNotification: (notification) {
          if (notification.metrics.axis == Axis.horizontal) {
            _maybeAutoPlayCurrentLivePhoto();
          }
          return false;
        },
        child: ExtendedImageGesturePageView.builder(
          controller: _pageController,
          itemCount: entries.length,
          scrollDirection: Axis.horizontal,
          onPageChanged: (index) {
            final delta = index - _currentIndex;
            if (delta != 0) {
              _lastPageDirection = delta > 0 ? 1 : -1;
            }
            _stopLivePhotoPlayback(
              clearAutoPlayMark: true,
              resetAnimatedImagePause: true,
            );
            _stopViewerVoiceSession();
            _isZoomedNotifier.value = false;
            _isHighZoomNotifier.value = false;
            if (_isPullingDown || _isPullResetting || !_pullState.value.isZero) {
              _cancelPullReset();
              _isPullingDown = false;
              _isPullingDownNotifier.value = false;
              _pullState.value = _PullTransformState.zero;
            }
            if (!_isPopping &&
                widget.hiddenSourcePhotoIdNotifier?.value != null) {
              widget.hiddenSourcePhotoIdNotifier!.value = null;
            }
            setState(() {
              _currentIndex = index;
            });
            _syncZoomHandle(index);
            _syncCurrentVoicePlaying();
            _precacheNeighbors(index);
            _scheduleAutoPlayCurrentLivePhoto();
          },
          itemBuilder: (context, index) {
            final photo = entries[index].photo;
            final thumbProvider = widget.thumbnailProviders[photo.id];
            final gestureKey = _gestureKeys.putIfAbsent(
              photo.id,
              () => GlobalKey<ExtendedImageGestureState>(),
            );

            Widget buildExtendedImage(
              ImageProvider imageProvider, {
              int replayGen = 0,
              FilterQuality filterQuality = FilterQuality.medium,
            }) {
              return ExtendedImage(
                key: ValueKey<String>(
                  replayGen == 0
                      ? 'viewer_img_${photo.id}'
                      : 'viewer_img_${photo.id}_$replayGen',
                ),
                extendedImageGestureKey: gestureKey,
                image: imageProvider,
                fit: BoxFit.contain,
                mode: ExtendedImageMode.gesture,
                enableSlideOutPage: false,
                gaplessPlayback: true,
                clearMemoryCacheWhenDispose: false,
                filterQuality: filterQuality,
                semanticLabel: '${photo.timeLabel}，${photo.caption}',
                // V10.0：按设置接入 `viewerDoubleTapZooms`（默认 false 保持双击心动点赞 +1；开启后落点 1.0x ↔ 2.5x 弹簧精准缩放）
                onDoubleTap: (state) => _handleDoubleTap(
                  state,
                  state.pointerDownPosition ??
                      MediaQuery.sizeOf(context).center(Offset.zero),
                  photo,
                ),
                initGestureConfigHandler: (state) {
                  return GestureConfig(
                    minScale: 0.78,
                    maxScale: 3.0,
                    initialScale: 1.0,
                    speed: 1.0,
                    inertialSpeed: 100.0,
                    inPageView: true,
                    initialAlignment: InitialAlignment.center,
                    gestureDetailsIsChanged: (details) =>
                        _handleGestureDetailsChanged(photo.id, details),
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
            }

            final Widget imageWidget;
            if (photo.isAnimatedImage) {
              imageWidget = ListenableBuilder(
                listenable: _motionControlListenable,
                builder: (context, _) {
                  final activeIdx = _currentIndex.clamp(0, entries.length - 1);
                  final bool shouldAnimate = _shouldPlayAnimatedImage(
                    photo,
                    index: index,
                    activeIndex: activeIdx,
                    isPulling: _isPullingDownNotifier.value,
                    isZoomed: _isZoomedNotifier.value,
                    isRouteHiding: _isRouteHidingNotifier.value,
                    isAppResumed: _isAppResumedNotifier.value,
                    isPausedByUser: _motionState.value.isAnimatedImagePaused,
                    reduceMotion: reduceMotion,
                  );
                  final provider = shouldAnimate
                      ? PhotoImageProviders.fullScreen(
                          photo.assetPath,
                          logicalScreenWidth: screenSize.width,
                          devicePixelRatio: devicePixelRatio,
                        )
                      : PhotoImageProviders.stillFullScreen(
                          photo.assetPath,
                          logicalScreenWidth: screenSize.width,
                          devicePixelRatio: devicePixelRatio,
                        );
                  return buildExtendedImage(
                    provider,
                    replayGen: shouldAnimate ? _animatedImageReplayGen : 0,
                  );
                },
              );
            } else {
              final baseImage = ValueListenableBuilder<bool>(
                valueListenable: _isHighZoomNotifier,
                builder: (context, isHighZoom, _) {
                  final bool useSharpZoom =
                      isHighZoom && index == _currentIndex;
                  final ImageProvider provider = useSharpZoom
                      ? PhotoImageProviders.forTier(
                          photo.assetPath,
                          tier: PhotoDecodeTier.fullZoomable,
                          logicalScreenWidth: screenSize.width * 1.25,
                          devicePixelRatio: devicePixelRatio,
                        )
                      : PhotoImageProviders.fullScreen(
                          photo.assetPath,
                          logicalScreenWidth: screenSize.width,
                          devicePixelRatio: devicePixelRatio,
                        );
                  return buildExtendedImage(
                    provider,
                    filterQuality: useSharpZoom
                        ? FilterQuality.high
                        : FilterQuality.medium,
                  );
                },
              );
              if (photo.isLivePhoto && photo.hasLocalMotionVideo) {
                imageWidget = Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    baseImage,
                    ValueListenableBuilder<_MotionPlaybackState>(
                      valueListenable: _motionState,
                      builder: (context, motion, _) {
                        if (!motion.mountTexture ||
                            motion.textureId == null ||
                            motion.photoId != photo.id ||
                            index != _currentIndex) {
                          return const SizedBox.shrink();
                        }
                        final double aspect =
                            motion.videoAspectRatio ??
                            _resolvedAspects[photo.id] ??
                            PhotoZoomRoute.resolvePhotoAspect(photo);
                        return Positioned.fill(
                          child: _MotionTextureFadeOverlay(
                            key: ValueKey<int>(motion.textureId!),
                            textureId: motion.textureId!,
                            aspectRatio: aspect,
                            visible:
                                motion.isLivePlaying && motion.hasFirstFrame,
                            reduceMotion: reduceMotion,
                          ),
                        );
                      },
                    ),
                  ],
                );
              } else {
                imageWidget = baseImage;
              }
            }

            if (reduceMotion) {
              return KeyedSubtree(
                key: ValueKey<String>(photo.id),
                child: imageWidget,
              );
            }

            return KeyedSubtree(
              key: ValueKey<String>(photo.id),
              child: ClipRect(
                child: AnimatedBuilder(
                animation: _pageController,
                builder: (context, child) {
                  final double page =
                      (_pageController.positions.length == 1 &&
                          _pageController.position.haveDimensions)
                      ? (_pageController.page ?? _currentIndex.toDouble())
                      : _currentIndex.toDouble();
                  final double delta = index - page;
                  if (delta >= 0.0 || delta <= -1.0) {
                    return child!;
                  }
                  final double lagDx = -delta * screenSize.width * 0.40;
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
            ),
            );
          },
        ),
      ),
    );
  }
}

/// 实况视频首帧淡入与播完淡出纹理覆层：
/// 仅在收到原生 `first_frame` 事件后挂载，彻底杜绝首帧黑闪，
/// 并通过 120ms `AnimatedOpacity` 与底层高清静帧自然衔接。
class _MotionTextureFadeOverlay extends StatefulWidget {
  const _MotionTextureFadeOverlay({
    super.key,
    required this.textureId,
    required this.aspectRatio,
    required this.visible,
    required this.reduceMotion,
  });

  final int textureId;
  final double aspectRatio;
  final bool visible;
  final bool reduceMotion;

  @override
  State<_MotionTextureFadeOverlay> createState() =>
      _MotionTextureFadeOverlayState();
}

class _MotionTextureFadeOverlayState extends State<_MotionTextureFadeOverlay> {
  late double _opacity;

  @override
  void initState() {
    super.initState();
    if (widget.reduceMotion) {
      _opacity = widget.visible ? 1.0 : 0.0;
    } else {
      _opacity = 0.0;
      if (widget.visible) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && widget.visible && _opacity != 1.0) {
            setState(() => _opacity = 1.0);
          }
        });
      }
    }
  }

  @override
  void didUpdateWidget(covariant _MotionTextureFadeOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible != oldWidget.visible ||
        widget.reduceMotion != oldWidget.reduceMotion) {
      final double target = widget.visible ? 1.0 : 0.0;
      if (_opacity != target) {
        _opacity = target;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final double safeAspect = widget.aspectRatio.isFinite
        ? widget.aspectRatio.clamp(0.15, 6.0)
        : 1.0;
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: _opacity,
        duration: widget.reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: Center(
          child: AspectRatio(
            aspectRatio: safeAspect,
            child: Texture(
              textureId: widget.textureId,
              filterQuality: FilterQuality.medium,
            ),
          ),
        ),
      ),
    );
  }
}
