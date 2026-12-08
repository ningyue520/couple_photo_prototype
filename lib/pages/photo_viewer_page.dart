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
import '../models/couple_space_model.dart';
import '../models/time_capsule_model.dart';
import '../models/voice_note_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/haptics_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/motion_player_service.dart';
import '../services/rituals_store.dart';
import '../services/sound_service.dart';
import '../services/sync/couple_space_store.dart';
import '../services/vault_service.dart';
import '../services/vault_store.dart';
import '../services/voice_note_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../utils/couple_label_parser.dart';
import '../utils/image_providers.dart';
import '../widgets/album_action_sheets.dart';
import '../widgets/co_view_danmaku_stage.dart';
import '../widgets/couple_co_view_overlay.dart';
import '../widgets/couple_postcard_exchange_panel.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/liquid_pullout_menu.dart';
import '../widgets/memory_search_sheet.dart';
import '../widgets/morandi_highlight_text.dart';
import '../widgets/photo_pin_notes_overlay.dart';
import '../widgets/photo_zoom_route.dart';
import '../widgets/postcard_export_sheet.dart';
import '../widgets/silk_shader_canvas.dart';
import '../widgets/sparkle_burst_overlay.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/viewer_exif_darkroom_sheet.dart';
import '../widgets/viewer_filmstrip_scrubber.dart';
import 'love_bucket_list_page.dart';
import 'tablet_clock_album_page.dart';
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
    this.coViewOverlayBuilder,
    this.pinNotesOverlayBuilder,
    this.customPostcardBackBuilder,
    this.coupleSpaceStore,
    this.initialCoViewing = false,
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

  /// V11.0 预留双人同屏（Co-View）浮层槽位（`pureMode` 为真时应隐去非核心控件）。
  final Widget Function(
    BuildContext context,
    LibraryPhotoEntry entry,
    bool pureMode,
  )?
  coViewOverlayBuilder;

  /// V11.0 预留图钉便签（Pin Notes）叠层槽位（挂于正面照片上层）。
  final Widget Function(
    BuildContext context,
    LibraryPhotoEntry entry,
    bool pureMode,
  )?
  pinNotesOverlayBuilder;

  /// V11.0 预留自定义明信片背面（如双人同步手记）槽位。
  final Widget Function(
    BuildContext context,
    LibraryPhotoEntry entry,
    bool embeddedSpreadMode,
  )?
  customPostcardBackBuilder;

  /// V11.0 可选双人实时共管仓库（未注入或单人未配对态 100% 零视觉变动）。
  final CoupleSpaceStore? coupleSpaceStore;

  /// V11.0 初始是否开启「双人同屏一起翻看」浮层（仅在已配对态生效）。
  final bool initialCoViewing;

  @override
  State<PhotoViewerPage> createState() => _PhotoViewerPageState();
}

enum _ViewerSpreadSideTab { postcard, exif }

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
  static SystemUiMode? _lastAppliedSystemUiMode;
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
  final GlobalKey _backCardKey = GlobalKey();
  final GlobalKey _backTopHandleKey = GlobalKey();
  final GlobalKey _backVoiceZoneKey = GlobalKey();
  final GlobalKey _backInputZoneKey = GlobalKey();
  final GlobalKey _filmstripZoneKey = GlobalKey();
  final GlobalKey _danmakuInputZoneKey = GlobalKey();
  final GlobalKey _wideSpreadBackKey = GlobalKey();
  final GlobalKey _moreButtonKey = GlobalKey();
  bool _isMoreMenuOpen = false;
  bool _openingClockAlbum = false;
  final TextEditingController _whisperController = TextEditingController();
  final FocusNode _whisperFocusNode = FocusNode();
  final TextEditingController _danmakuController = TextEditingController();
  final FocusNode _danmakuFocusNode = FocusNode(
    debugLabel: 'co_view_danmaku_input',
  );
  final ValueNotifier<bool> _isCurrentVoicePlayingNotifier =
      ValueNotifier<bool>(false);
  bool _viewerVoiceSessionRequested = false;

  // 缓存 _liveEntries，按 libraryRevision 惰性刷新，避免每次 build O(N) 重建
  int _liveEntriesCacheRev = -1;
  List<LibraryPhotoEntry>? _liveEntriesSourceRef;
  bool? _liveEntriesFollowCache;
  List<LibraryPhotoEntry>? _liveEntriesCache;

  // 入场动画完成门控：延后 HDR 色域切换、邻页预热、尺寸解析与 372dp 右侧栏挂载至转场落定
  Animation<double>? _trackedRouteAnimation;
  bool _routeEntranceCompleted = false;
  bool _deferredPostEntranceStarted = false;
  bool _hdrAcquired = false;
  bool _landscapeSupportAcquired = false;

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
  bool _lastWideSpread = false;
  double _frontStageWidth = 0.0;
  _ViewerSpreadSideTab _spreadSideTab = _ViewerSpreadSideTab.postcard;
  bool _hasOpenedSpreadExifTab = false;
  bool _spreadSidePaneCollapsed = false;
  bool _coViewingEnabled = false;
  bool _pinNoteModeActive = false;
  final ValueNotifier<String> _selectedCoViewBubbleNotifier =
      ValueNotifier<String>(CoupleCoViewOverlay.microReactionBubbles.first);
  List<LibraryPhotoEntry>? _coViewCrossAlbumEntries;
  String? _waitingSyncCoViewPhotoId;
  Timer? _coViewSyncWaitTimer;
  bool _coViewSyncTimedOut = false;
  final Map<String, bool> _localFavoriteIntent = <String, bool>{};
  final Set<String> _togglingFavoritePhotoIds = <String>{};
  bool _deleteFlowBusy = false;
  late final String _coViewSessionId;
  String? _applyingRemoteCoViewPhotoId;
  bool _exchangeVoiceBusy = false;
  Completer<bool>? _activeExchangeVoiceCompleter;
  final ValueNotifier<Rect?> _livePhotoContentRectNotifier =
      ValueNotifier<Rect?>(null);
  final MorandiHighlightScopeController _postcardHighlightScope =
      MorandiHighlightScopeController();
  late final ValueNotifier<
    ({bool isPaired, bool hasUnboundNotice, String? coViewSessionId})
  >
  _coupleModeNotifier;
  late final Listenable _bottomDanmakuListenable;
  late Listenable _viewerRootListenable;
  late Listenable _bottomBarInteractionListenable;
  late Listenable _favoriteHeartListenable;
  late Listenable _exchangePostcardListenable;
  late Listenable _purePlaybackListenable;
  final FocusNode _keyboardFocusNode = FocusNode(
    debugLabel: 'photo_viewer_keyboard',
  );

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

  // 长按实况/动图/留声重播状态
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
    final int libRev = widget.libraryStore.libraryRevision;
    final List<LibraryPhotoEntry> sourceEntries =
        _coViewCrossAlbumEntries ?? widget.entries;
    final List<LibraryPhotoEntry>? cached = _liveEntriesCache;
    if (cached != null &&
        _liveEntriesCacheRev == libRev &&
        identical(_liveEntriesSourceRef, sourceEntries) &&
        _liveEntriesFollowCache == _followRelocatedEntries) {
      return cached;
    }
    // 跟随仓库同步最新元数据、移册与删除变化
    final List<LibraryPhotoEntry> synced = <LibraryPhotoEntry>[];
    Map<String, LibraryPhotoEntry>? globalByPhotoId;
    for (final entry in sourceEntries) {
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
    final List<LibraryPhotoEntry> result = List<LibraryPhotoEntry>.unmodifiable(
      synced,
    );
    _liveEntriesCache = result;
    _liveEntriesCacheRev = libRev;
    _liveEntriesSourceRef = sourceEntries;
    _liveEntriesFollowCache = _followRelocatedEntries;
    return result;
  }

  AdaptivePhotoTheme _resolveViewerTheme(PhotoItem photo) {
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: widget.libraryStore.effectiveGalleryTheme(),
      photo: photo,
      ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
    );
  }

  ({bool isPaired, bool hasUnboundNotice, String? coViewSessionId})
  _readCoupleModeSnapshot() {
    final coupleStore = widget.coupleSpaceStore;
    return (
      isPaired: coupleStore?.isPaired ?? false,
      hasUnboundNotice: coupleStore?.hasUnreadPartnerUnboundNotice ?? false,
      coViewSessionId: coupleStore?.coViewState?.sessionId,
    );
  }

  void _rebuildCachedListenables() {
    _viewerRootListenable = Listenable.merge(<Listenable>[
      widget.libraryStore,
      _coupleModeNotifier,
    ]);
    _favoriteHeartListenable = Listenable.merge(<Listenable>[
      widget.interactionStore,
      if (widget.coupleSpaceStore != null) widget.coupleSpaceStore!,
    ]);
    _bottomBarInteractionListenable = Listenable.merge(<Listenable>[
      _isCurrentVoicePlayingNotifier,
      widget.interactionStore,
      if (widget.coupleSpaceStore != null) widget.coupleSpaceStore!,
    ]);
    _exchangePostcardListenable = Listenable.merge(<Listenable>[
      widget.interactionStore,
      VoiceNoteService.instance.playbackStateNotifier,
      VoiceNoteService.instance.recordStateNotifier,
    ]);
    _purePlaybackListenable = Listenable.merge(<Listenable>[
      _motionState,
      _isCurrentVoicePlayingNotifier,
      widget.interactionStore,
    ]);
  }

  @override
  void initState() {
    super.initState();
    _motionOwnerToken = MotionPlayerService.instance.acquireOwnerToken();
    _coViewSessionId =
        'coview_${DateTime.now().millisecondsSinceEpoch}';
    _currentIndex = widget.initialIndex.clamp(
      0,
      math.max(0, widget.entries.length - 1),
    );
    final LibraryPhotoEntry? initialEntry = widget.entries.isNotEmpty
        ? widget.entries[_currentIndex]
        : null;
    _coViewingEnabled =
        widget.initialCoViewing &&
        initialEntry != null &&
        _isEntryCoViewDeliverable(widget.coupleSpaceStore, initialEntry);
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
    _bottomDanmakuListenable = Listenable.merge(<Listenable>[
      _isPullingDownNotifier,
      _danmakuFocusNode,
    ]);
    _coupleModeNotifier = ValueNotifier<
      ({bool isPaired, bool hasUnboundNotice, String? coViewSessionId})
    >(_readCoupleModeSnapshot());
    _rebuildCachedListenables();
    widget.hideViewerPhotoNotifier?.addListener(_onHideViewerPhotoChanged);
    VoiceNoteService.instance.playbackStateNotifier.addListener(
      _syncCurrentVoicePlaying,
    );
    widget.interactionStore.addListener(_syncCurrentVoicePlaying);
    widget.libraryStore.addListener(_onLibraryStoreUpdatedForCoView);
    widget.coupleSpaceStore?.addListener(_onCoupleCoViewUpdated);
    WidgetsBinding.instance.addObserver(this);
    _motionEventSub = MotionPlayerService.instance.events.listen(
      _onMotionPlayerEvent,
      onError: (_) {},
    );

    _restoreSystemUi();
    // R2-P1-APP-04: 从首页悬浮药丸等入口以 initialCoViewing=true 跟随进入时，
    // 主动回发 Follower 加入信号，确保 Leader 端实时显示「2 人同屏」。
    if (_coViewingEnabled) {
      final coupleStore = widget.coupleSpaceStore;
      final existingCoView = coupleStore?.coViewState;
      if (coupleStore != null &&
          coupleStore.isPaired &&
          existingCoView != null &&
          existingCoView.isFollowing &&
          existingCoView.leaderDeviceId.trim().isNotEmpty &&
          existingCoView.leaderDeviceId != coupleStore.myDeviceId) {
        scheduleMicrotask(() {
          if (!mounted || !_coViewingEnabled || !coupleStore.isPaired) return;
          final currentRemote = coupleStore.coViewState;
          if (currentRemote != null &&
              currentRemote.isFollowing &&
              currentRemote.leaderDeviceId != coupleStore.myDeviceId) {
            unawaited(
              coupleStore
                  .joinCoViewAsFollower(currentRemote)
                  .catchError((Object _) => false),
            );
          }
        });
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncZoomHandle(
        _currentIndex,
        resolveAspect: _routeEntranceCompleted,
      );
      if (_routeEntranceCompleted) {
        _startDeferredPostEntranceWork();
      }
    });
  }

  void _attachRouteEntranceObserver() {
    final Animation<double>? routeAnim = ModalRoute.of(context)?.animation;
    if (!identical(_trackedRouteAnimation, routeAnim)) {
      _trackedRouteAnimation?.removeStatusListener(_onRouteAnimationStatus);
      _trackedRouteAnimation = routeAnim;
      routeAnim?.addStatusListener(_onRouteAnimationStatus);
    }
    if (!_routeEntranceCompleted &&
        (routeAnim == null ||
            routeAnim.status == AnimationStatus.completed ||
            AppMotion.reduceMotionOf(context))) {
      _completeRouteEntrance(scheduleRebuild: false);
    }
  }

  void _onRouteAnimationStatus(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.completed && !_routeEntranceCompleted) {
      _completeRouteEntrance(scheduleRebuild: true);
    }
  }

  void _completeRouteEntrance({required bool scheduleRebuild}) {
    if (_routeEntranceCompleted) return;
    _routeEntranceCompleted = true;
    if (!_hdrAcquired) {
      _hdrAcquired = true;
      unawaited(ViewerDisplayController.acquireHdrColorMode(mode: 'hdr'));
    }
    if (!_landscapeSupportAcquired) {
      _landscapeSupportAcquired = true;
      unawaited(ViewerDisplayController.acquireLandscapeSupport());
    }
    if (scheduleRebuild && mounted) {
      setState(() {});
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isPopping) return;
      _startDeferredPostEntranceWork();
    });
  }

  void _startDeferredPostEntranceWork() {
    if (!mounted || _isPopping || _deferredPostEntranceStarted) return;
    _deferredPostEntranceStarted = true;
    _syncZoomHandle(_currentIndex, resolveAspect: true);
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
    var needRebuildListenables = false;
    if (!identical(oldWidget.libraryStore, widget.libraryStore)) {
      oldWidget.libraryStore.removeListener(_onLibraryStoreUpdatedForCoView);
      widget.libraryStore.addListener(_onLibraryStoreUpdatedForCoView);
      needRebuildListenables = true;
    }
    if (!identical(oldWidget.interactionStore, widget.interactionStore)) {
      oldWidget.interactionStore.removeListener(_syncCurrentVoicePlaying);
      widget.interactionStore.addListener(_syncCurrentVoicePlaying);
      needRebuildListenables = true;
    }
    if (!identical(oldWidget.coupleSpaceStore, widget.coupleSpaceStore)) {
      oldWidget.coupleSpaceStore?.removeListener(_onCoupleCoViewUpdated);
      widget.coupleSpaceStore?.addListener(_onCoupleCoViewUpdated);
      needRebuildListenables = true;
      final prevMode = _coupleModeNotifier.value;
      final nextMode = _readCoupleModeSnapshot();
      if (prevMode.isPaired != nextMode.isPaired) {
        _postcardHighlightScope.resetForScope();
      }
      if (prevMode != nextMode) {
        _coupleModeNotifier.value = nextMode;
      }
    }
    if (needRebuildListenables) {
      _rebuildCachedListenables();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _attachRouteEntranceObserver();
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
    if (!resumed) {
      _postcardHighlightScope.clearFocus();
    }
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
    _coViewSyncWaitTimer?.cancel();
    _coViewSyncWaitTimer = null;
    _motionAutoPlayTimer?.cancel();
    _motionFirstFrameFallbackTimer?.cancel();
    _motionFadeDisposeTimer?.cancel();
    _motionSessionGen += 1;
    unawaited(_motionEventSub?.cancel().catchError((Object _) {}));
    _motionEventSub = null;
    _stopViewerVoiceSession();
    final activeVoiceCompleter = _activeExchangeVoiceCompleter;
    _activeExchangeVoiceCompleter = null;
    if (activeVoiceCompleter != null && !activeVoiceCompleter.isCompleted) {
      activeVoiceCompleter.complete(false);
    }
    if (_coViewingEnabled) {
      _coViewingEnabled = false;
      final coupleStore = widget.coupleSpaceStore;
      final currentEntry = _liveEntries.isNotEmpty
          ? _liveEntries[_currentIndex.clamp(0, _liveEntries.length - 1)]
          : null;
      if (coupleStore != null && coupleStore.isPaired && currentEntry != null) {
        final CoViewState? existingState = coupleStore.coViewState;
        final bool isFollowerOfPartnerSession =
            existingState != null &&
            existingState.isFollowing &&
            existingState.leaderDeviceId.trim().isNotEmpty &&
            existingState.leaderDeviceId != coupleStore.myDeviceId;
        final String sessionId = existingState?.sessionId ?? _coViewSessionId;
        final String albumId = currentEntry.album.albumId;
        final String photoId = currentEntry.photo.id;
        scheduleMicrotask(() {
          try {
            if (!coupleStore.isPaired) return;
            if (isFollowerOfPartnerSession) {
              // R2-P1-APP-04: Follower 退出看图页仅退出参与，绝不篡改 Leader 身份解散对方会话。
              unawaited(
                coupleStore
                    .leaveCoViewAsFollower()
                    .catchError((Object _) => false),
              );
            } else {
              unawaited(
                coupleStore
                    .broadcastCoViewState(
                      sessionId: sessionId,
                      activeAlbumId: albumId,
                      activePhotoId: photoId,
                      isFollowing: false,
                    )
                    .catchError((Object _) => false),
              );
            }
          } catch (_) {
            // 仓库已释放时安全忽略，绝不在 dispose 期间同步触发 notifyListeners。
          }
        });
      }
    }
    VoiceNoteService.instance.playbackStateNotifier.removeListener(
      _syncCurrentVoicePlaying,
    );
    widget.interactionStore.removeListener(_syncCurrentVoicePlaying);
    widget.libraryStore.removeListener(_onLibraryStoreUpdatedForCoView);
    widget.coupleSpaceStore?.removeListener(_onCoupleCoViewUpdated);
    widget.hideViewerPhotoNotifier?.removeListener(_onHideViewerPhotoChanged);
    WidgetsBinding.instance.removeObserver(this);
    unawaited(
      MotionPlayerService.instance.disposeTexture(
        _motionState.value.textureId,
        _motionOwnerToken,
      ),
    );
    _trackedRouteAnimation?.removeStatusListener(_onRouteAnimationStatus);
    _trackedRouteAnimation = null;
    _precacheQueue.clear();
    if (_hdrAcquired) {
      _hdrAcquired = false;
      unawaited(ViewerDisplayController.releaseHdrColorMode());
    }
    if (_landscapeSupportAcquired) {
      _landscapeSupportAcquired = false;
      unawaited(ViewerDisplayController.releaseLandscapeSupport());
    }
    _restoreSystemUi();
    if (_doubleTapZoomListener != null) {
      _doubleTapZoomController.removeListener(_doubleTapZoomListener!);
      _doubleTapZoomListener = null;
    }
    _doubleTapZoomController.dispose();
    _keyboardFocusNode.dispose();
    _flipController.dispose();
    _peekController.dispose();
    _pullResetController.dispose();
    _pullState.dispose();
    _livePhotoContentRectNotifier.dispose();
    _postcardHighlightScope.dispose();
    _coupleModeNotifier.dispose();
    _selectedCoViewBubbleNotifier.dispose();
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
    _danmakuFocusNode.dispose();
    _danmakuController.dispose();
    _pageController.dispose();
    clearGestureDetailsCache();
    super.dispose();
  }

  void _onLibraryStoreUpdatedForCoView() {
    if (!mounted || !_coViewingEnabled || _isPopping) return;
    if (_waitingSyncCoViewPhotoId == null) return;
    final coupleStore = widget.coupleSpaceStore;
    final coState = coupleStore?.coViewState;
    if (coupleStore == null ||
        !coupleStore.isPaired ||
        coState == null ||
        !coState.isFollowing ||
        coState.leaderDeviceId == coupleStore.myDeviceId) {
      return;
    }
    _followRemoteCoViewTarget(coState, coupleStore);
  }

  bool _isPhotoHiddenForMe(CoupleSpaceStore? coupleStore, String photoId) {
    if (coupleStore == null || !coupleStore.isPaired) return false;
    final canonical = coupleStore.mergeEngine.resolveCanonicalPhotoId(photoId);
    final rec = coupleStore.mergeEngine.photos[canonical];
    return rec != null && rec.hiddenByMemberIds.contains(coupleStore.myMemberId);
  }

  bool _isEntryCoViewDeliverable(
    CoupleSpaceStore? coupleStore,
    LibraryPhotoEntry entry,
  ) {
    if (coupleStore == null || !coupleStore.isPaired) return false;
    if (TimeCapsuleEntry.isForbiddenVaultPath(entry.photo.assetPath)) {
      return false;
    }
    if (_isPhotoHiddenForMe(coupleStore, entry.photo.id)) {
      return false;
    }
    return coupleStore.isPhotoDeliverableToPartner(
      photoId: entry.photo.id,
      albumId: entry.album.albumId,
    );
  }

  void _clearCoViewWaitingState({bool updateState = true}) {
    _coViewSyncWaitTimer?.cancel();
    _coViewSyncWaitTimer = null;
    if (_waitingSyncCoViewPhotoId == null && !_coViewSyncTimedOut) return;
    if (updateState && mounted) {
      setState(() {
        _waitingSyncCoViewPhotoId = null;
        _coViewSyncTimedOut = false;
      });
    } else {
      _waitingSyncCoViewPhotoId = null;
      _coViewSyncTimedOut = false;
    }
  }

  void _startCoViewWaitingForPhoto(String targetId, {bool forceRestart = false}) {
    if (!mounted) return;
    if (!forceRestart &&
        _waitingSyncCoViewPhotoId == targetId &&
        !_coViewSyncTimedOut &&
        _coViewSyncWaitTimer != null) {
      return;
    }
    _coViewSyncWaitTimer?.cancel();
    setState(() {
      _waitingSyncCoViewPhotoId = targetId;
      _coViewSyncTimedOut = false;
    });
    _coViewSyncWaitTimer = Timer(const Duration(seconds: 8), () {
      _coViewSyncWaitTimer = null;
      if (!mounted ||
          !_coViewingEnabled ||
          _waitingSyncCoViewPhotoId != targetId) {
        return;
      }
      setState(() => _coViewSyncTimedOut = true);
    });
  }

  void _pruneGestureKeysWindow(List<LibraryPhotoEntry> entries, int centerIndex) {
    if (_gestureKeys.length <= 7 || entries.isEmpty) return;
    final int minIdx = math.max(0, centerIndex - 3);
    final int maxIdx = math.min(entries.length - 1, centerIndex + 3);
    final Set<String> keepIds = <String>{
      for (int i = minIdx; i <= maxIdx; i++) entries[i].photo.id,
    };
    _gestureKeys.removeWhere((id, _) => !keepIds.contains(id));
  }

  void _onCoupleCoViewUpdated() {
    if (!mounted) return;
    final prevMode = _coupleModeNotifier.value;
    final nextMode = _readCoupleModeSnapshot();
    if (prevMode.isPaired != nextMode.isPaired) {
      _postcardHighlightScope.resetForScope();
    }
    if (prevMode != nextMode) {
      _coupleModeNotifier.value = nextMode;
    }
    if (!_coViewingEnabled || _isPopping) return;
    final coupleStore = widget.coupleSpaceStore;
    if (coupleStore == null || !coupleStore.isPaired) {
      // R2-P1-APP-04: 看图同屏期间遭遇主动或伴侣解绑，立即安全复位同屏态、停计时器并失焦弹幕输入。
      if (_danmakuFocusNode.hasFocus) {
        _danmakuFocusNode.unfocus();
      }
      _clearCoViewWaitingState(updateState: false);
      setState(() {
        _coViewingEnabled = false;
        _waitingSyncCoViewPhotoId = null;
        _coViewSyncTimedOut = false;
      });
      return;
    }
    final coState = coupleStore.coViewState;
    if (coState == null ||
        !coState.isFollowing ||
        coState.activePhotoId.trim().isEmpty) {
      _clearCoViewWaitingState();
      return;
    }
    // 只跟随伴侣发出的翻页信令（不自激回环）
    if (coState.leaderDeviceId == coupleStore.myDeviceId) {
      _clearCoViewWaitingState();
      return;
    }
    _followRemoteCoViewTarget(coState, coupleStore);
  }

  bool _matchesCoViewPhotoId(
    CoupleSpaceStore coupleStore,
    String candidatePhotoId,
    String targetActivePhotoId,
  ) {
    if (candidatePhotoId == targetActivePhotoId) return true;
    final canonicalCandidate = coupleStore.mergeEngine.resolveCanonicalPhotoId(
      candidatePhotoId,
    );
    if (canonicalCandidate == targetActivePhotoId) return true;
    final canonicalTarget = coupleStore.mergeEngine.resolveCanonicalPhotoId(
      targetActivePhotoId,
    );
    return canonicalCandidate == canonicalTarget;
  }

  void _followRemoteCoViewTarget(
    CoViewState coState,
    CoupleSpaceStore coupleStore,
  ) {
    final targetId = coState.activePhotoId.trim();
    if (targetId.isEmpty) return;

    // 严禁远端跟看信令强行翻出本机「仅对我隐藏」或私享/暗室照片
    if (_isPhotoHiddenForMe(coupleStore, targetId)) {
      _clearCoViewWaitingState();
      return;
    }

    final entries = _liveEntries;
    if (entries.isNotEmpty) {
      final safeIdx = _currentIndex.clamp(0, entries.length - 1);
      if (_matchesCoViewPhotoId(coupleStore, entries[safeIdx].photo.id, targetId)) {
        _clearCoViewWaitingState();
        return;
      }
      final localIdx = entries.indexWhere(
        (e) =>
            _matchesCoViewPhotoId(coupleStore, e.photo.id, targetId) &&
            _isEntryCoViewDeliverable(coupleStore, e),
      );
      if (localIdx >= 0) {
        _clearCoViewWaitingState();
        if (!_pageController.hasClients) {
          if (_currentIndex != localIdx && mounted) {
            setState(() => _currentIndex = localIdx);
          }
          return;
        }
        final targetPhotoId = entries[localIdx].photo.id;
        _applyingRemoteCoViewPhotoId = targetPhotoId;
        final duration = AppMotion.reduceMotionOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 240);
        unawaited(
          _pageController
              .animateToPage(
                localIdx,
                duration: duration,
                curve: Curves.easeOutCubic,
              )
              .whenComplete(() {
                if (_applyingRemoteCoViewPhotoId == targetPhotoId) {
                  _applyingRemoteCoViewPhotoId = null;
                }
              }),
        );
        return;
      }
    }

    // 当前相册未命中 -> 跨相册扫描全库公开共享相册，严格跳过本机已隐藏与 personal 层相册
    LibraryPhotoEntry? crossEntry;
    bool blockedByLocalIsolation = false;
    if (coState.activeAlbumId.trim().isNotEmpty) {
      final hintedAlbum = widget.libraryStore.albumById(coState.activeAlbumId);
      if (hintedAlbum != null) {
        for (final p in hintedAlbum.photos) {
          if (_matchesCoViewPhotoId(coupleStore, p.id, targetId)) {
            final candidate = LibraryPhotoEntry(album: hintedAlbum, photo: p);
            if (_isEntryCoViewDeliverable(coupleStore, candidate)) {
              crossEntry = candidate;
            } else {
              blockedByLocalIsolation = true;
            }
            break;
          }
        }
      }
    }
    if (crossEntry == null && !blockedByLocalIsolation) {
      for (final candidate in widget.libraryStore.orderedPhotoEntries) {
        if (_matchesCoViewPhotoId(coupleStore, candidate.photo.id, targetId)) {
          if (_isEntryCoViewDeliverable(coupleStore, candidate)) {
            crossEntry = candidate;
          } else {
            blockedByLocalIsolation = true;
          }
          break;
        }
      }
    }

    if (blockedByLocalIsolation) {
      _clearCoViewWaitingState();
      return;
    }

    if (crossEntry != null) {
      final targetAlbum = crossEntry.album;
      final nextEntries = targetAlbum.photos
          .where((p) => !_isPhotoHiddenForMe(coupleStore, p.id))
          .map((p) => LibraryPhotoEntry(album: targetAlbum, photo: p))
          .toList(growable: false);
      final targetIdx = nextEntries.indexWhere(
        (e) => e.photo.id == crossEntry!.photo.id,
      );
      if (targetIdx >= 0 && mounted) {
        final targetPhotoId = nextEntries[targetIdx].photo.id;
        _applyingRemoteCoViewPhotoId = targetPhotoId;
        _liveEntriesCacheRev = -1;
        _coViewSyncWaitTimer?.cancel();
        _coViewSyncWaitTimer = null;
        setState(() {
          _coViewCrossAlbumEntries = nextEntries;
          _currentIndex = targetIdx;
          _waitingSyncCoViewPhotoId = null;
          _coViewSyncTimedOut = false;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (_pageController.hasClients) {
            _pageController.jumpToPage(targetIdx);
          }
          if (_applyingRemoteCoViewPhotoId == targetPhotoId) {
            _applyingRemoteCoViewPhotoId = null;
          }
          _syncZoomHandle(targetIdx);
          _syncCurrentVoicePlaying();
        });
        return;
      }
    }

    // 伴侣正在看的照片尚未同步落盘到本地 -> 居中给温和进度提示（含 8s 超时回退），等待同步到达后自动跳入
    _startCoViewWaitingForPhoto(targetId);
  }

  Rect _estimatePhotoContentRect(Size stageSize, PhotoItem photo) {
    if (stageSize.isEmpty) return Offset.zero & stageSize;
    final Rect? liveRect = _livePhotoContentRectNotifier.value;
    if (liveRect != null &&
        !liveRect.isEmpty &&
        liveRect.width.isFinite &&
        liveRect.height.isFinite) {
      return liveRect;
    }
    final gestureDetails = _gestureKeys[photo.id]?.currentState?.gestureDetails;
    final Rect? destRect = gestureDetails?.destinationRect;
    if (destRect != null &&
        !destRect.isEmpty &&
        destRect.width.isFinite &&
        destRect.height.isFinite) {
      return destRect;
    }
    return PhotoZoomRoute.computeContainedPhotoRect(
      screenSize: stageSize,
      photo: photo,
      aspectOverride: _resolvedAspects[photo.id],
    );
  }

  List<String> _authorOptions() {
    final paired = widget.coupleSpaceStore?.isPaired ?? false;
    if (!paired) {
      final self = CoupleLabelParser.primarySender(
        widget.libraryStore.coupleLabel,
      );
      return <String>[self];
    }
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
    _flipPeekTimer?.cancel();
    _flipPeekTimer = null;
    if (widget.interactionStore.hasDiscoveredFlip ||
        AppMotion.reduceMotionOf(context)) {
      return;
    }
    _flipPeekTimer = Timer(const Duration(milliseconds: 900), () async {
      _flipPeekTimer = null;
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
    if (pure) {
      _postcardHighlightScope.clearFocus();
    }
    _pureRotationHintTimer?.cancel();
    _pureRotationHintTimer = null;
    final nextShowOverlay = !pure;
    if (_showOverlay != nextShowOverlay ||
        _showPureRotationHint ||
        (pure && _pinNoteModeActive)) {
      setState(() {
        _showOverlay = nextShowOverlay;
        _showPureRotationHint = false;
        if (pure) {
          _pinNoteModeActive = false;
        }
      });
    }
    _setSystemImmersive(pure);
  }

  void _setSystemImmersive(bool immersive) {
    if (_isPureModeImmersive == immersive) return;
    _isPureModeImmersive = immersive;
    final SystemUiMode targetMode = immersive
        ? SystemUiMode.immersiveSticky
        : SystemUiMode.edgeToEdge;
    if (_lastAppliedSystemUiMode == targetMode) return;
    _lastAppliedSystemUiMode = targetMode;
    try {
      SystemChrome.setEnabledSystemUIMode(targetMode);
    } catch (_) {
      // 测试环境忽略
    }
  }

  void _restoreSystemUi() {
    _isPureModeImmersive = false;
    if (_lastAppliedSystemUiMode == SystemUiMode.edgeToEdge) return;
    _lastAppliedSystemUiMode = SystemUiMode.edgeToEdge;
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
    _postcardHighlightScope.resetForScope();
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

  void _syncZoomHandle(int index, {bool resolveAspect = true}) {
    final entries = _liveEntries;
    if (entries.isEmpty || index < 0 || index >= entries.length) return;
    final photo = entries[index].photo;
    final Size screenSize = MediaQuery.sizeOf(context);
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final provider = photo.isAnimatedImage
        ? PhotoImageProviders.stillFullScreen(
            photo.assetPath,
            logicalScreenWidth: screenSize.width,
            devicePixelRatio: dpr,
          )
        : PhotoImageProviders.fullScreen(
            photo.assetPath,
            logicalScreenWidth: screenSize.width,
            devicePixelRatio: dpr,
          );
    if (widget.zoomHandle != null) {
      widget.zoomHandle!.activePhoto = photo;
      widget.zoomHandle!.activeProvider = provider;
      widget.zoomHandle!.activeAspectRatio = _resolvedAspects[photo.id];
    }
    if (resolveAspect) {
      _resolvePhotoAspect(photo, provider);
    }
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
    final double logicalWidth = MediaQuery.sizeOf(context).width;
    final double devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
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
              logicalScreenWidth: logicalWidth,
              devicePixelRatio: devicePixelRatio,
            )
          : PhotoImageProviders.fullScreen(
              photo.assetPath,
              logicalScreenWidth: logicalWidth,
              devicePixelRatio: devicePixelRatio,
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
    final Rect? destRect = details?.destinationRect;
    final Rect? nextLiveRect = (destRect != null &&
            !destRect.isEmpty &&
            destRect.width.isFinite &&
            destRect.height.isFinite)
        ? destRect
        : null;
    final double scale = details?.totalScale ?? 1.0;
    final bool zoomed = scale > 1.04;
    final bool highZoom = scale > 1.35;
    if (zoomed) {
      _stopLivePhotoPlayback();
    }
    final bool rectChanged = _livePhotoContentRectNotifier.value != nextLiveRect;
    if (!rectChanged &&
        _isZoomedNotifier.value == zoomed &&
        _isHighZoomNotifier.value == highZoom) {
      return;
    }
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      if (rectChanged) {
        _livePhotoContentRectNotifier.value = nextLiveRect;
      }
      if (_isZoomedNotifier.value != zoomed) {
        _isZoomedNotifier.value = zoomed;
      }
      if (_isHighZoomNotifier.value != highZoom) {
        _isHighZoomNotifier.value = highZoom;
      }
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_livePhotoContentRectNotifier.value != nextLiveRect) {
          _livePhotoContentRectNotifier.value = nextLiveRect;
        }
        final double latestScale = _currentImageScale();
        final latestZoomed = latestScale > 1.04;
        final latestHighZoom = latestScale > 1.35;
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
    // 极净手势契约：静态普通照片长按不触发魔杖光尘过载。
  }

  void _handleLongPressMove(LongPressMoveUpdateDetails details) {
    // 极净手势契约：仅限实况图/动图与有留声照片按住播放，无静态图魔杖光尘拖尾。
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
      _isHighZoomNotifier.value = endScale > 1.35;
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
      final bool highZoom = nextScale > 1.35;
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
      _isHighZoomNotifier.value = endScale > 1.35;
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

  Future<void> _handleCalibratePhotoTakenAt(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme,
    DateTime calibratedDateTime,
  ) async {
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
  }

  void _handleDarkroomColorSwatchTap(
    DarkroomColorSwatch swatch,
    AdaptivePhotoTheme theme,
  ) {
    if (!mounted) return;
    _postcardHighlightScope.clearFocus();
    unawaited(
      showMemorySearchSheet(
        context,
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
        theme: theme,
        initialColorToneKey: swatch.toneKey,
        onOpenAlbum: (album) {
          if (!mounted) return;
          final latest = widget.libraryStore.albumById(album.albumId) ?? album;
          if (latest.photos.isEmpty) {
            GlassToast.show(
              context,
              '《${latest.title}》暂无可查看的照片',
              theme: theme,
              icon: Icons.photo_album_outlined,
            );
            return;
          }
          final albumEntries = latest.photos
              .map((photo) => LibraryPhotoEntry(album: latest, photo: photo))
              .toList(growable: false);
          Navigator.of(context).push<void>(
            GalleryPageRoute<void>(
              builder: (_) => PhotoViewerPage(
                entries: albumEntries,
                initialIndex: 0,
                interactionStore: widget.interactionStore,
                libraryStore: widget.libraryStore,
                thumbnailProviders: widget.thumbnailProviders,
                ritualsStore: widget.ritualsStore,
                coupleSpaceStore: widget.coupleSpaceStore,
              ),
            ),
          );
        },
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
                coupleSpaceStore: widget.coupleSpaceStore,
              ),
            ),
          );
        },
      ),
    );
  }

  KeyEventResult _handleViewerKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || _isPopping) {
      return KeyEventResult.ignored;
    }
    if (ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    final FocusNode? primary = FocusManager.instance.primaryFocus;
    final BuildContext? primaryCtx = primary?.context;
    final bool editingText =
        _whisperFocusNode.hasFocus ||
        _danmakuFocusNode.hasFocus ||
        (primary != null &&
            primary != _keyboardFocusNode &&
            primaryCtx != null &&
            (primaryCtx.widget is EditableText ||
                primaryCtx.findAncestorWidgetOfExactType<EditableText>() !=
                    null));
    if (editingText) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        primary?.unfocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape &&
        _postcardHighlightScope.isFocusing) {
      _postcardHighlightScope.clearFocus();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape && _pinNoteModeActive) {
      setState(() => _pinNoteModeActive = false);
      return KeyEventResult.handled;
    }
    if (_isFlipped) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        _snapFlipTo(false);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (_isZoomedNotifier.value &&
        (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
            event.logicalKey == LogicalKeyboardKey.arrowRight)) {
      return KeyEventResult.ignored;
    }
    final entries = _liveEntries;
    if (entries.isEmpty) return KeyEventResult.ignored;
    final int safeIdx = _currentIndex.clamp(0, entries.length - 1);
    final PhotoItem currentPhoto = entries[safeIdx].photo;

    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      if (safeIdx > 0) {
        _jumpToIndexFromFilmstrip(safeIdx - 1, immediate: false);
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      if (safeIdx < entries.length - 1) {
        _jumpToIndexFromFilmstrip(safeIdx + 1, immediate: false);
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _exitViewerWithCurrentRect();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.space) {
      if (currentPhoto.isMotion) {
        final motion = _motionState.value;
        final bool playing =
            motion.isLivePlaying && motion.photoId == currentPhoto.id;
        if (playing) {
          _stopLivePhotoPlayback(
            clearAutoPlayMark: true,
            resetAnimatedImagePause: false,
          );
        } else {
          unawaited(
            _startLivePhotoPlayback(currentPhoto, isManualReplay: true),
          );
        }
        return KeyEventResult.handled;
      }
      if (widget.interactionStore.hasVoiceNote(currentPhoto.id)) {
        unawaited(_toggleCurrentPhotoVoice(currentPhoto));
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  Future<void> _openExifDarkroomSheet(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme, {
    required bool isWideSpread,
  }) async {
    if (_isPopping) return;
    _postcardHighlightScope.clearFocus();
    if (isWideSpread) {
      _stopLivePhotoPlayback();
      _stopViewerVoiceSession();
      if (mounted) {
        setState(() {
          _showOverlay = true;
          _spreadSidePaneCollapsed = false;
          _spreadSideTab = _ViewerSpreadSideTab.exif;
          _hasOpenedSpreadExifTab = true;
        });
      }
      return;
    }
    if (_darkroomSheetOpen) return;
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
        onCalibrateTakenAt: (calibratedDateTime) =>
            _handleCalibratePhotoTakenAt(entry, theme, calibratedDateTime),
        onColorSwatchTap: (swatch) =>
            _handleDarkroomColorSwatchTap(swatch, theme),
        onFlipToPostcardTap: _isFlipped ? null : () => _snapFlipTo(true),
      );
    } finally {
      _darkroomSheetOpen = false;
    }
  }

  void _snapFlipTo(bool flipToBack, {double velocityY = 0.0}) {
    _stopViewerVoiceSession();
    if (!flipToBack) {
      _postcardHighlightScope.clearFocus();
    }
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
      final danmakuInputRect = _globalRectOf(
        _danmakuInputZoneKey,
        inflate: 8.0,
      );
      if (danmakuInputRect != null &&
          danmakuInputRect.contains(event.position)) {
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
          _postcardHighlightScope.clearFocus();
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
        _isPopping ||
        _pinNoteModeActive) {
      return;
    }
    // 极净手势契约：同屏态单击专用于发射指尖涟漪，不切纯净模式、不误退看图页。
    if (_coViewingEnabled && (widget.coupleSpaceStore?.isPaired ?? false)) {
      return;
    }
    // 极净手势契约：单击照片（含上下留白）一律仅切换纯净模式，禁止点击留白直接退出看图页。
    _setPureMode(_showOverlay);
  }

  void _exitViewerWithCurrentRect({Offset? departureVelocity}) {
    _postcardHighlightScope.clearFocus();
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

  DualHeartState _resolveEffectiveFavoriteState(
    PhotoItem photo,
    CoupleSpaceStore? coupleStore, {
    String? albumId,
  }) {
    final bool localFav = widget.interactionStore.isFavorite(photo.id);
    if (coupleStore != null &&
        coupleStore.isPaired &&
        coupleStore.isPhotoDeliverableToPartner(
          photoId: photo.id,
          albumId: albumId,
        )) {
      final DualHeartState coupleState = coupleStore.dualHeartStateOf(photo.id);
      final bool mineLiked =
          _localFavoriteIntent[photo.id] ??
          (coupleState.includesMine || localFav);
      final bool partnerLiked = coupleState.includesPartner;
      if (mineLiked && partnerLiked) return DualHeartState.mutual;
      if (mineLiked) return DualHeartState.mineOnly;
      if (partnerLiked) return DualHeartState.partnerOnly;
      return DualHeartState.none;
    }
    return localFav ? DualHeartState.mineOnly : DualHeartState.none;
  }

  Future<void> _togglePhotoFavorite(
    PhotoItem photo, {
    required AdaptivePhotoTheme theme,
    required DualHeartState currentState,
    String? albumId,
  }) async {
    if (_togglingFavoritePhotoIds.contains(photo.id)) return;
    _togglingFavoritePhotoIds.add(photo.id);
    try {
      final bool nextLiked = !currentState.includesMine;
      final bool willBecomeMutual = nextLiked && currentState.includesPartner;
      unawaited(
        HapticsService.instance.trigger(
          willBecomeMutual ? HapticCue.sparkleCharge : HapticCue.lightTap,
        ),
      );
      // 0 延迟同步落盘本地布尔收藏（单/双人态均立即生效）
      widget.interactionStore.setFavorite(photo.id, nextLiked);
      final coupleStore = widget.coupleSpaceStore;
      if (coupleStore != null &&
          coupleStore.isPaired &&
          coupleStore.isPhotoDeliverableToPartner(
            photoId: photo.id,
            albumId: albumId,
          )) {
        setState(() => _localFavoriteIntent[photo.id] = nextLiked);
        try {
          await coupleStore.toggleDualHeart(
            photoId: photo.id,
            liked: nextLiked,
          );
          if (mounted) {
            setState(() => _localFavoriteIntent.remove(photo.id));
            if (willBecomeMutual) {
              GlassToast.show(
                context,
                '达成金色双人挚爱 · 已开启防误删保护锁',
                theme: theme,
                icon: Icons.auto_awesome_rounded,
              );
            }
          }
        } catch (_) {
          if (mounted) {
            setState(() => _localFavoriteIntent.remove(photo.id));
          }
        }
      }
    } finally {
      _togglingFavoritePhotoIds.remove(photo.id);
    }
  }

  Widget _buildUnifiedFavoriteHeartButton({
    required PhotoItem photo,
    required AdaptivePhotoTheme theme,
    required CoupleSpaceStore? coupleStore,
    String? albumId,
  }) {
    return ListenableBuilder(
      listenable: _favoriteHeartListenable,
      builder: (context, _) {
        final effectiveState = _resolveEffectiveFavoriteState(
          photo,
          coupleStore,
          albumId: albumId,
        );
        return DualFavoriteHeartButton(
          key: const Key('viewer_dual_favorite_heart_btn'),
          theme: theme,
          stateOverride: effectiveState,
          showLabel: false,
          onToggle: () => unawaited(
            _togglePhotoFavorite(
              photo,
              theme: theme,
              currentState: effectiveState,
              albumId: albumId,
            ),
          ),
        );
      },
    );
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

  Future<void> _openClockAlbumForPhoto(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme,
  ) async {
    if (_openingClockAlbum || !mounted) return;
    _openingClockAlbum = true;
    try {
      V3HapticsBridge.trigger('light_tap');
      _stopLivePhotoPlayback(
        clearAutoPlayMark: true,
        resetAnimatedImagePause: true,
      );
      _stopViewerVoiceSession();
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          enableSwipeBack: false,
          builder: (_) => TabletClockAlbumPage(
            libraryStore: widget.libraryStore,
            interactionStore: widget.interactionStore,
            theme: theme,
            coupleSpaceStore: widget.coupleSpaceStore,
            initialPhotoId: entry.photo.id,
            openDockOnEnter: true,
          ),
        ),
      );
    } finally {
      _openingClockAlbum = false;
    }
  }

  Future<void> _openMoreActions(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme,
  ) async {
    if (_isMoreMenuOpen || _isPopping || !mounted) return;
    _postcardHighlightScope.clearFocus();
    V3HapticsBridge.trigger('light_tap');
    setState(() => _isMoreMenuOpen = true);
    try {
      final bool showTabletClockEntry = AppWindowSpec.of(context).useLeftNavRail;
      final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
      final int pinCount = coupleStore != null
          ? coupleStore.mergeEngine.pinNotesForPhoto(entry.photo.id).length
          : 0;
      final List<LiquidPulloutMenuAction> actions = <LiquidPulloutMenuAction>[
        // 顶部高频核心创作与互动动作（含单/双人皆可本地使用的「贴角落批注」）
        LiquidPulloutMenuAction(
          icon: Icons.auto_awesome_mosaic_outlined,
          label: '生成明信片分享',
          isPrimary: true,
          onTap: () {
            if (!mounted) return;
            showPostcardExportSheet(
              context,
              entry: entry,
              libraryStore: widget.libraryStore,
              interactionStore: widget.interactionStore,
              theme: theme,
            );
          },
        ),
        LiquidPulloutMenuAction(
          icon: Icons.edit_note_rounded,
          label: '编辑心情短句与地点',
          isPrimary: true,
          onTap: () {
            if (!mounted) return;
            unawaited(() async {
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
            }());
          },
        ),
        if (coupleStore != null)
          LiquidPulloutMenuAction(
            key: const Key('viewer_pin_note_tile'),
            icon: _pinNoteModeActive
                ? Icons.push_pin_rounded
                : Icons.push_pin_outlined,
            label: _pinNoteModeActive ? '退出贴批注' : '贴角落批注',
            isPrimary: true,
            accentTint: _pinNoteModeActive,
            trailingBadge: pinCount > 0 ? '$pinCount 条' : null,
            onTap: () {
              if (!mounted) return;
              HapticsService.instance.trigger(HapticCue.lightTap);
              setState(() {
                _pinNoteModeActive = !_pinNoteModeActive;
                if (_pinNoteModeActive && !_showOverlay) {
                  _showOverlay = true;
                }
              });
            },
          ),
        LiquidPulloutMenuAction(
          key: const Key('viewer_time_frame_tile'),
          icon: Icons.camera_enhance_outlined,
          label: '以此图跨时空同框',
          isPrimary: true,
          onTap: () {
            if (!mounted) return;
            unawaited(() async {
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
            }());
          },
        ),
        LiquidPulloutMenuAction(
          key: const Key('viewer_light_bucket_tile'),
          icon: Icons.checklist_rounded,
          label: '点亮恋爱小事',
          isPrimary: true,
          onTap: () {
            if (!mounted) return;
            unawaited(() async {
              _stopLivePhotoPlayback(
                clearAutoPlayMark: true,
                resetAnimatedImagePause: true,
              );
              _stopViewerVoiceSession();
              final RitualsStore? externalStore = widget.ritualsStore;
              final RitualsStore store = externalStore ?? RitualsStore();
              try {
                if (externalStore == null) {
                  await store.load().catchError((Object _) {});
                  if (!mounted) return;
                }
                await showBucketQuickLightSheet(
                  context,
                  theme: theme,
                  libraryStore: widget.libraryStore,
                  ritualsStore: store,
                  entry: entry,
                  coupleSpaceStore: widget.coupleSpaceStore,
                );
              } finally {
                if (externalStore == null) {
                  try {
                    await store.flushChanges();
                  } catch (_) {}
                  store.dispose();
                }
              }
            }());
          },
        ),
        // 下方 0.6px 细分隔线收纳其余全部既有动作项
        if (coupleStore != null &&
            coupleStore.isPaired &&
            (_isEntryCoViewDeliverable(coupleStore, entry) ||
                _coViewingEnabled))
          LiquidPulloutMenuAction(
            key: const Key('viewer_coview_toggle_tile'),
            icon: _coViewingEnabled
                ? Icons.stop_screen_share_outlined
                : Icons.group_outlined,
            label: _coViewingEnabled ? '退出双人同屏一起看' : '开启双人同屏一起看',
            accentTint: _coViewingEnabled,
            onTap: () {
              if (!mounted) return;
              _toggleCoViewing(entry);
            },
          ),
        LiquidPulloutMenuAction(
          key: const Key('viewer_exif_darkroom_tile'),
          icon: Icons.tune_rounded,
          label: '照片暗房参数与主色调',
          onTap: () {
            if (!mounted) return;
            unawaited(
              _openExifDarkroomSheet(
                entry,
                theme,
                isWideSpread: _wideSpreadSnapshot,
              ),
            );
          },
        ),
        if (showTabletClockEntry)
          LiquidPulloutMenuAction(
            key: const Key('viewer_clock_album_tile'),
            icon: Icons.schedule_rounded,
            label: '以此图开启桌面时钟',
            onTap: () {
              if (!mounted) return;
              unawaited(_openClockAlbumForPhoto(entry, theme));
            },
          ),
        LiquidPulloutMenuAction(
          icon: Icons.photo_album_outlined,
          label: '设为「${entry.album.title}」封面',
          onTap: () {
            if (!mounted) return;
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
          LiquidPulloutMenuAction(
            icon: Icons.drive_file_move_outlined,
            label: '移动到其他相册',
            onTap: () {
              if (!mounted) return;
              unawaited(() async {
                _stopLivePhotoPlayback(
                  clearAutoPlayMark: true,
                  resetAnimatedImagePause: true,
                );
                _stopViewerVoiceSession();
                await widget.onRequestMovePhoto!(context, entry);
                if (!mounted) return;
                _reconcileEntriesAfterMutation();
              }());
            },
          ),
        LiquidPulloutMenuAction(
          key: const Key('viewer_move_to_vault_tile'),
          icon: Icons.lock_outline_rounded,
          label: '移入隐私暗室',
          onTap: () {
            if (!mounted) return;
            unawaited(_movePhotoToVault(entry, theme));
          },
        ),
        LiquidPulloutMenuAction(
          icon: Icons.delete_outline_rounded,
          label: '删除这张照片',
          isDestructive: true,
          onTap: () {
            if (!mounted) return;
            unawaited(_softDeleteCurrentPhoto(entry, theme));
          },
        ),
      ];

      // 基于当前照片与视口形态计算首帧底层光学兜底指标，并在打开瞬间异步局部像素精采，
      // 确保保留毛玻璃磨砂质感的同时，在暗图、亮图与高对比复杂纹理/边界图上均 100% 清晰可读。
      final Color photoPrimary = entry.photo.primaryAuraColor;
      final double fallbackPhotoLum = entry.photo.isLightTone != null
          ? (entry.photo.isLightTone!
                ? math.max(0.64, photoPrimary.computeLuminance())
                : math.min(0.32, photoPrimary.computeLuminance()))
          : photoPrimary.computeLuminance().clamp(0.18, 0.82);
      final LiquidGlassBackdropMetrics initialPhotoBackdrop =
          LiquidGlassBackdropMetrics(
            luminance: fallbackPhotoLum,
            contrastStdDev: _wideSpreadSnapshot ? 0.22 : 0.16,
            tintColor: photoPrimary,
          );
      final LiquidGlassBackdropMetrics? wideCanvasBackdrop =
          _wideSpreadSnapshot
          ? LiquidGlassBackdropMetrics(
              luminance: theme.surfacePrimary.computeLuminance(),
              contrastStdDev: 0.04,
              tintColor: theme.surfacePrimary,
            )
          : null;

      await showLiquidPulloutMenu<void>(
        context: context,
        theme: theme,
        anchorKey: _moreButtonKey,
        actions: actions,
        maxPrimaryActions: 5,
        enableBlur: true,
        backdropMetrics: initialPhotoBackdrop,
        backdropImagePath: entry.photo.assetPath,
        backdropSampleRegion: _wideSpreadSnapshot
            ? const Rect.fromLTWH(0.55, 0.06, 0.45, 0.62)
            : const Rect.fromLTWH(0.32, 0.08, 0.66, 0.58),
        canvasBlendBackdrop: wideCanvasBackdrop,
        canvasBlendWeight: _wideSpreadSnapshot ? 0.45 : 0.0,
      );
    } finally {
      if (mounted && _isMoreMenuOpen) {
        setState(() => _isMoreMenuOpen = false);
      }
    }
  }

  Future<void> _movePhotoToVault(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme,
  ) async {
    if (_deletingPhoto || _isTrashBusy) return;
    _postcardHighlightScope.clearFocus();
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
    if (_coViewingEnabled) {
      _exitCoViewing(entry);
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
    if (_deleteFlowBusy || _isTrashBusy || _deletingPhoto) return;
    _postcardHighlightScope.clearFocus();
    _deleteFlowBusy = true;
    try {
      final coupleStore = widget.coupleSpaceStore;
      if (coupleStore != null && coupleStore.isPaired) {
        final dualState = coupleStore.dualHeartStateOf(entry.photo.id);
        if (dualState == DualHeartState.mutual ||
            dualState == DualHeartState.partnerOnly) {
          final action = await showGalleryModalSheet<String>(
            context: context,
            theme: theme,
            presentation: GallerySheetPresentation.centeredDialog,
            title: dualState == DualHeartState.mutual
                ? '这是一张双人共同挚爱'
                : '伴侣点亮了这张照片',
            subtitle: '建议优先仅在你的视野中隐藏，不打扰对方的珍藏',
            builder: (sheetCtx) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SpringPressable(
                  onTap: () {
                    if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
                    Navigator.of(sheetCtx).pop('hide_mine');
                  },
                  borderRadius: 14,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      color: theme.controlActiveBg,
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '仅在我这里隐藏（推荐）',
                      style: ThemeTypography.bodyStyle(
                        color: theme.controlActiveFg,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                SpringPressable(
                  onTap: () {
                    if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
                    Navigator.of(sheetCtx).pop('trash_both');
                  },
                  borderRadius: 14,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      color: theme.surfaceSecondary,
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '仍移入 30 天共同回收站',
                      style: ThemeTypography.bodyStyle(
                        color: theme.dangerColor,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
          if (!mounted || action == null) return;
          if (action == 'hide_mine') {
            if (_coViewingEnabled) {
              _exitCoViewing(entry);
            }
            await coupleStore.hidePhotoForMeOnly(
              photoId: entry.photo.id,
              hidden: true,
            );
            if (!mounted) return;
            GlassToast.show(
              context,
              '已仅在你的视野中隐藏，伴侣端完整保留',
              theme: theme,
              icon: Icons.visibility_off_outlined,
            );
            return;
          }
        }
      }
      if (_isTrashBusy || _deletingPhoto) return;
      if (_coViewingEnabled) {
        _exitCoViewing(entry);
      }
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
    } finally {
      _deleteFlowBusy = false;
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
    final AppWindowSpec windowSpec = AppWindowSpec.of(context);

    return Focus(
      focusNode: _keyboardFocusNode,
      autofocus: true,
      onKeyEvent: _handleViewerKeyEvent,
      child: PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          if (_postcardHighlightScope.isFocusing) {
            _postcardHighlightScope.clearFocus();
            return;
          }
          if (_pinNoteModeActive) {
            setState(() => _pinNoteModeActive = false);
            return;
          }
          _exitViewerWithCurrentRect();
        }
      },
      child: ListenableBuilder(
        listenable: _viewerRootListenable,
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
          final bool baseOverlayVisible =
              (_showOverlay &&
                  !_isPopping &&
                  !_isDraggingFlipUp &&
                  !_isDraggingFlipDown) ||
              (_isFlipped && !_isDraggingFlipDown);
          final String indexText =
              '${(safeIdx + 1).toString().padLeft(2, '0')} / ${entries.length.toString().padLeft(2, '0')}';

          final AdaptivePhotoTheme theme = _resolveViewerTheme(currentPhoto);
          final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
          final bool isCouplePaired =
              coupleStore != null && coupleStore.isPaired;
          final bool isPhotoSharedWithPartner =
              isCouplePaired &&
              coupleStore.isPhotoDeliverableToPartner(
                photoId: currentPhoto.id,
                albumId: currentEntry.album.albumId,
              );
          final bool canCoViewCurrent = _isEntryCoViewDeliverable(
            coupleStore,
            currentEntry,
          );
          final bool isWideSpread = windowSpec.useLeftNavRail;
          final bool isTabletPortraitCard =
              windowSpec.isTabletDevice && !isWideSpread;
          final bool wasWideSpread = _lastWideSpread;
          _lastWideSpread = isWideSpread;
          _wideSpreadSnapshot = isWideSpread;
          if (wasWideSpread &&
              !isWideSpread &&
              _postcardHighlightScope.isFocusing) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                _postcardHighlightScope.clearFocus();
              }
            });
          }
          final double spreadRightWidth = screenSize.width >= 1024.0
              ? 372.0
              : (screenSize.width * 0.40).clamp(320.0, 368.0);
          final bool showSpreadSidePane =
              isWideSpread &&
              _showOverlay &&
              !_isPopping &&
              !_spreadSidePaneCollapsed;
          final bool mountSpreadSideContent =
              showSpreadSidePane && _routeEntranceCompleted;
          _frontStageWidth = showSpreadSidePane
              ? (screenSize.width - spreadRightWidth)
              : screenSize.width;
          if (widget.zoomHandle != null) {
            widget.zoomHandle!.activeStageInsets = showSpreadSidePane
                ? EdgeInsets.only(right: spreadRightWidth)
                : EdgeInsets.zero;
          }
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
                  final double keyboardBottom = MediaQuery.viewInsetsOf(
                    backCtx,
                  ).bottom;
                  // 始终保持固定不变的 MediaQuery -> Padding -> 卡片树拓扑，
                  // 防止键盘拉起时根节点类型切换触发 TextField 销毁重建导致输入法秒关。
                  final authorOptions = _authorOptions();
                  final effectiveAuthor = _resolvedActiveAuthor(authorOptions);
                  final bool isPostcardPanelVisible = embeddedSpreadMode
                      ? (_spreadSideTab == _ViewerSpreadSideTab.postcard &&
                            showSpreadSidePane)
                      : (_isFlipped &&
                            !_isDraggingFlipDown &&
                            !_isDraggingFlipUp);
                  final Widget backCard =
                      widget.customPostcardBackBuilder?.call(
                        backCtx,
                        currentEntry,
                        embeddedSpreadMode,
                      ) ??
                      (isPhotoSharedWithPartner
                          ? _buildCoupleExchangePostcard(
                              coupleStore: coupleStore,
                              theme: theme,
                              entry: currentEntry,
                              photo: currentPhoto,
                              embeddedSpreadMode: embeddedSpreadMode,
                              isPanelVisible: isPostcardPanelVisible,
                            )
                          : ListenableBuilder(
                              listenable: widget.interactionStore,
                              builder: (context, _) {
                                final whispers = widget.interactionStore
                                    .whispersFor(currentPhoto);
                                return FloatingCrystalPostcard(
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
                                      !embeddedSpreadMode &&
                                      _isDraggingFlipDown,
                                  embeddedSpreadMode: embeddedSpreadMode,
                                  isPanelVisible: isPostcardPanelVisible,
                                  highlightScopeController:
                                      _postcardHighlightScope,
                                  onAuthorChanged: (author) {
                                    V3HapticsBridge.trigger('glass_switch');
                                    setState(() => _activeAuthor = author);
                                  },
                                  onSubmit: () => _submitWhisper(currentPhoto),
                                  onFlipBack: () => _snapFlipTo(false),
                                  onDarkroomInfoTap: embeddedSpreadMode
                                      ? null
                                      : () => unawaited(
                                          _openExifDarkroomSheet(
                                            currentEntry,
                                            theme,
                                            isWideSpread: isWideSpread,
                                          ),
                                        ),
                                  onExportPostcard: () =>
                                      showPostcardExportSheet(
                                        context,
                                        entry: currentEntry,
                                        libraryStore: widget.libraryStore,
                                        interactionStore:
                                            widget.interactionStore,
                                        theme: theme,
                                      ),
                                  voiceNote: widget.interactionStore
                                      .voiceNoteFor(currentPhoto.id),
                                  voiceTargetKey: _voiceTargetKeyFor(
                                    currentPhoto.id,
                                  ),
                                  onVoiceNoteSaved: (saved) =>
                                      _handleSavePhotoVoiceNote(
                                        currentPhoto,
                                        saved,
                                      ),
                                  onVoiceNoteDeleted: () =>
                                      _handleDeletePhotoVoiceNote(currentPhoto),
                                  cardContainerKey: _backCardKey,
                                  topHandleZoneKey: _backTopHandleKey,
                                  voiceBarZoneKey: _backVoiceZoneKey,
                                  inputBarZoneKey: _backInputZoneKey,
                                  resolveHighlights: (note) => widget
                                      .interactionStore
                                      .whisperHighlightsFor(
                                        currentPhoto.id,
                                        note,
                                      ),
                                  onUpdateHighlights: (note, highlights) =>
                                      widget.interactionStore
                                          .updateWhisperHighlights(
                                            photoId: currentPhoto.id,
                                            note: note,
                                            highlights: highlights,
                                          ),
                                );
                              },
                            ));
                  final Widget boundedBackCard =
                      (!embeddedSpreadMode && isTabletPortraitCard)
                      ? Center(
                          child: ConstrainedBox(
                            key: const Key(
                              'viewer_tablet_portrait_postcard_bounds',
                            ),
                            constraints: const BoxConstraints(maxWidth: 560.0),
                            child: backCard,
                          ),
                        )
                      : backCard;
                  return MediaQuery.removePadding(
                    context: backCtx,
                    removeBottom: keyboardBottom > 0,
                    child: Padding(
                      padding: EdgeInsets.only(bottom: keyboardBottom),
                      child: boundedBackCard,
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
                            IgnorePointer(
                              ignoring:
                                  !_isFlipped ||
                                  _isDraggingFlipUp ||
                                  _isDraggingFlipDown ||
                                  rawV < 0.96,
                              child: cachedBackCard ??= Transform(
                                alignment: Alignment.center,
                                transform: Matrix4.rotationX(math.pi),
                                child: buildBackPostcard(),
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                );

          final bool isCompactPhoneLandscape =
              windowSpec.isCompactHeight && !isWideSpread;
          final bool showCoViewOverlay =
              coupleStore != null &&
              _coViewingEnabled &&
              !_isPopping &&
              (isWideSpread || !_isFlipped) &&
              ((isCouplePaired &&
                      _showOverlay &&
                      (canCoViewCurrent ||
                          _waitingSyncCoViewPhotoId != null)) ||
                  coupleStore.hasUnreadPartnerUnboundNotice);

          final Widget mainStageStack = Stack(
            fit: StackFit.expand,
            children: <Widget>[
              // 1. 照片主舞台（零重影转场协调 + 下拉跟手缩回 + 3D 翻面）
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

              // 2. 双人同屏（Co-View）浮层：位于照片之上、顶/底栏之下；
              // 顶部 34dp 细条紧贴顶栏下方零撞车；平板对开态将 3 枚涟漪轻胶囊并入顶条同行，
              // 彻底废除所有硬编码 bottomInset 偏移，且显式消费轻点发涟漪绝不透传底层。
              if (widget.coViewOverlayBuilder != null)
                Positioned.fill(
                  child: widget.coViewOverlayBuilder!(
                    context,
                    currentEntry,
                    !_showOverlay || _isPopping,
                  ),
                )
              else if (showCoViewOverlay)
                Positioned.fill(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final mediaPad = MediaQuery.paddingOf(context);
                      final double coViewKb =
                          MediaQuery.viewInsetsOf(context).bottom;
                      final bool hideTopBarForCompactKb =
                          screenSize.height < 460.0 && coViewKb > 0.0;
                      final double coViewTopInset = baseOverlayVisible
                          ? mediaPad.top + 54.0
                          : 0.0;
                      return ValueListenableBuilder<Rect?>(
                        valueListenable: _livePhotoContentRectNotifier,
                        builder: (context, _, _) {
                          final rect = _estimatePhotoContentRect(
                            constraints.biggest,
                            currentPhoto,
                          );
                          return ValueListenableBuilder<String>(
                            valueListenable: _selectedCoViewBubbleNotifier,
                            builder: (context, selectedBubble, _) {
                              return CoupleCoViewOverlay(
                                key: const Key('viewer_couple_co_view_overlay'),
                                store: coupleStore,
                                theme: theme,
                                activeAlbumId: currentEntry.album.albumId,
                                activePhotoId: currentPhoto.id,
                                sessionId:
                                    coupleStore.coViewState?.sessionId ??
                                    _coViewSessionId,
                                contentRect: rect,
                                topInset: coViewTopInset,
                                showTopBar: !hideTopBarForCompactKb,
                                showBottomMicroDock: false,
                                inlineMicroDockInTopBar: showSpreadSidePane,
                                avoidTopPinBanner: _pinNoteModeActive,
                                onBeforeTapRipple: () {
                                  if (_danmakuFocusNode.hasFocus) {
                                    _danmakuFocusNode.unfocus();
                                    return true;
                                  }
                                  return false;
                                },
                                onInlineMicroBubbleEmit: (label) => unawaited(
                                  _emitCoViewDanmaku(
                                    currentEntry,
                                    label,
                                    styleTag:
                                        label == CoViewDanmakuStage.heartToken
                                        ? 'heart'
                                        : CoViewDanmaku.defaultStyleTag,
                                  ),
                                ),
                                selectedMicroBubble: selectedBubble,
                                onSelectedMicroBubbleChanged: (nextBubble) {
                                  if (_selectedCoViewBubbleNotifier.value !=
                                      nextBubble) {
                                    _selectedCoViewBubbleNotifier.value =
                                        nextBubble;
                                  }
                                },
                                onExitCoView: () =>
                                    _exitCoViewing(currentEntry),
                              );
                            },
                          );
                        },
                      );
                    },
                  ),
                ),

              // 3. 角落微光批注叠层（消灭右下悬空常驻「📌 贴批注」，收进右上角 `…` 轻菜单；
              // 激活态顶部单行轻提示并严格拦截点击不透传底层，贴完自动退回普通态；已有批注按原逻辑展示）
              if (widget.pinNotesOverlayBuilder != null &&
                  (isWideSpread || !_isFlipped))
                Positioned.fill(
                  child: widget.pinNotesOverlayBuilder!(
                    context,
                    currentEntry,
                    !_showOverlay || _isPopping,
                  ),
                )
              else if (coupleStore != null && (isWideSpread || !_isFlipped))
                Positioned.fill(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final mediaPad = MediaQuery.paddingOf(context);
                      final double pinTopHintInset = baseOverlayVisible
                          ? mediaPad.top + (showCoViewOverlay ? 96.0 : 54.0)
                          : mediaPad.top + 8.0;
                      final double pinTopReserve = baseOverlayVisible
                          ? mediaPad.top + (showCoViewOverlay ? 98.0 : 58.0)
                          : mediaPad.top + 12.0;
                      final double pinBottomReserve = baseOverlayVisible
                          ? mediaPad.bottom +
                                (showSpreadSidePane
                                    ? (entries.length > 1 ? 76.0 : 28.0)
                                    : (isCompactPhoneLandscape
                                          ? 68.0
                                          : (entries.length > 1
                                                ? 156.0
                                                : 112.0))) +
                                (showCoViewOverlay ? 52.0 : 0.0)
                          : mediaPad.bottom + 16.0;
                      return ValueListenableBuilder<Rect?>(
                        valueListenable: _livePhotoContentRectNotifier,
                        builder: (context, _, _) {
                          final rect = _estimatePhotoContentRect(
                            constraints.biggest,
                            currentPhoto,
                          );
                          return PhotoPinNotesOverlay(
                            key: const Key('viewer_couple_pin_notes_overlay'),
                            store: coupleStore,
                            theme: theme,
                            photoId: currentPhoto.id,
                            contentRect: rect,
                            isChromeVisible: _showOverlay && !_isPopping,
                            requireExplicitPinMode: true,
                            showFloatingTogglePill: false,
                            pinModeActive: _pinNoteModeActive,
                            onPinModeChanged: (nextActive) {
                              if (mounted && _pinNoteModeActive != nextActive) {
                                setState(() => _pinNoteModeActive = nextActive);
                              }
                            },
                            topHintInset: pinTopHintInset,
                            topOverlayReserve: pinTopReserve,
                            bottomOverlayReserve: pinBottomReserve,
                          );
                        },
                      );
                    },
                  ),
                ),

              // 4. 顶部严格单行透明栏（手机与平板统一将方向锁与配对同屏圆钮收入单行，切纯净模式即刻 unmount）
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: ValueListenableBuilder<bool>(
                  valueListenable: _isPullingDownNotifier,
                  builder: (context, isPulling, _) {
                    final bool mountTopExtras =
                        !_isPopping &&
                        baseOverlayVisible &&
                        (isWideSpread || !_isFlipped);
                    final List<Widget> topTrailingExtras = <Widget>[
                      if (mountTopExtras)
                        ViewerOrientationLockPill(
                          key: const Key('viewer_orientation_lock_pill'),
                          buttonKey: const Key('viewer_orientation_lock_btn'),
                          lockMode: _orientationLockMode,
                          theme: theme,
                          compactIconOnly: !isWideSpread,
                          embeddedInTopBar: isWideSpread,
                          onTap: () => unawaited(_toggleOrientationLock(theme)),
                        ),
                      if (mountTopExtras &&
                          isCouplePaired &&
                          (canCoViewCurrent || _coViewingEnabled))
                        Semantics(
                          button: true,
                          selected: _coViewingEnabled,
                          excludeSemantics: true,
                          label: _coViewingEnabled ? '退出同屏一起看' : '开启同屏一起看',
                          child: Tooltip(
                            message: _coViewingEnabled ? '退出同屏' : '双人同屏',
                            child: SpringPressable(
                              key: const Key('viewer_toggle_coview_btn'),
                              onTap: () => _toggleCoViewing(currentEntry),
                              borderRadius: 999,
                              rippleColor: theme.accent,
                              hapticCue: 'light_tap',
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minWidth: 44,
                                  minHeight: 44,
                                ),
                                child: Center(
                                  child: AnimatedContainer(
                                    duration: reduceMotion
                                        ? Duration.zero
                                        : AppMotion.quickSwitch,
                                    curve: AppMotion.switchCurve,
                                    width: 36,
                                    height: 36,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: _coViewingEnabled
                                          ? theme.controlActiveBg
                                          : theme.glassFillElevated,
                                      border: Border.all(
                                        color: _coViewingEnabled
                                            ? theme.controlActiveBg
                                            : theme.cardBorderColor,
                                        width: 0.65,
                                      ),
                                    ),
                                    child: Icon(
                                      _coViewingEnabled
                                          ? Icons.group_rounded
                                          : Icons.group_outlined,
                                      size: 17,
                                      color: _coViewingEnabled
                                          ? theme.controlActiveFg
                                          : theme.textPrimary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (isWideSpread &&
                          _spreadSidePaneCollapsed &&
                          !_isPopping)
                        Semantics(
                          button: true,
                          excludeSemantics: true,
                          label: '展开明信片与 EXIF 侧栏',
                          child: SpringPressable(
                            key: const Key('viewer_spread_expand_btn'),
                            onTap: () {
                              HapticsService.instance.trigger(
                                HapticCue.lightTap,
                              );
                              setState(() => _spreadSidePaneCollapsed = false);
                            },
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minWidth: 44,
                                minHeight: 44,
                              ),
                              child: Center(
                                child: Container(
                                  height: 36,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    color: theme.glassFillElevated,
                                    border: Border.all(
                                      color: theme.cardBorderColor,
                                      width: theme.cardBorderWidth,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Icon(
                                        Icons
                                            .keyboard_double_arrow_left_rounded,
                                        size: 15,
                                        color: theme.accent,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        '侧栏',
                                        style: ThemeTypography.metaStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          color: theme.textPrimary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ];
                    return ViewerTopOverlayBar(
                      visible: baseOverlayVisible && !isPulling,
                      isFlipped: !isWideSpread && _isFlipped,
                      indexText: indexText,
                      theme: theme,
                      onBackTap: _exitViewerWithCurrentRect,
                      onDarkroomInfoTap: showSpreadSidePane
                          ? null
                          : () => unawaited(
                              _openExifDarkroomSheet(
                                currentEntry,
                                theme,
                                isWideSpread: isWideSpread,
                              ),
                            ),
                      extraTrailingActions: topTrailingExtras,
                      moreButtonKey: _moreButtonKey,
                      isMoreMenuOpen: _isMoreMenuOpen,
                      onMoreTap: () => _openMoreActions(currentEntry, theme),
                    );
                  },
                ),
              ),

              // 5. 正面底部统一流式 Column（物理 0 重叠）：
              // 极净单行同屏弹幕输入条 -> 时光对比胶囊 -> 36dp 胶片条 -> 单卡一体玻璃信息岛（软键盘弹出时局部平滑抬起不重建看图页）
              if (isWideSpread || !_isFlipped)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Builder(
                    builder: (context) {
                      final double kb = MediaQuery.viewInsetsOf(context).bottom;
                      final double safeTopPad =
                          MediaQuery.paddingOf(context).top;
                      return ListenableBuilder(
                        listenable: _bottomDanmakuListenable,
                        builder: (context, _) {
                          final bool isPulling = _isPullingDownNotifier.value;
                          final bool overlayVisible =
                              baseOverlayVisible && !isPulling;
                          final PhotoItem? pairedOrigin =
                              _resolvePublicPairedOrigin(currentPhoto);
                          final bool showDanmakuBar =
                              showCoViewOverlay &&
                              canCoViewCurrent &&
                              widget.coViewOverlayBuilder == null &&
                              isCouplePaired &&
                              overlayVisible;
                          final bool danmakuKeyboardOpen =
                              showDanmakuBar && kb > 0.0;
                          final bool hideLowerForKeyboard = danmakuKeyboardOpen;
                          final double topSafeReserve =
                              safeTopPad +
                              (screenSize.height < 460.0 ? 12.0 : 96.0);
                          const double estimatedInputBarHeight = 56.0;
                          final double maxBottom = math.max(
                            0.0,
                            screenSize.height -
                                topSafeReserve -
                                estimatedInputBarHeight,
                          );
                          final double targetBottom = danmakuKeyboardOpen
                              ? math.min(kb + 6.0, maxBottom)
                              : 0.0;

                          return AnimatedPadding(
                            duration: reduceMotion
                                ? Duration.zero
                                : const Duration(milliseconds: 140),
                            curve: Curves.easeOutCubic,
                            padding: EdgeInsets.only(bottom: targetBottom),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                if (showDanmakuBar)
                                  KeyedSubtree(
                                    key: _danmakuInputZoneKey,
                                    child: Padding(
                                      padding: EdgeInsets.fromLTRB(
                                        isCompactPhoneLandscape ? 14 : 16,
                                        0,
                                        isCompactPhoneLandscape ? 14 : 16,
                                        showSpreadSidePane &&
                                                entries.length <= 1
                                            ? math.max(
                                                MediaQuery.paddingOf(
                                                  context,
                                                ).bottom,
                                                10.0,
                                              )
                                            : 6.0,
                                      ),
                                      child: ValueListenableBuilder<String>(
                                        valueListenable:
                                            _selectedCoViewBubbleNotifier,
                                        builder: (context, selectedBubble, _) {
                                          final Widget inputBar =
                                              CoViewDanmakuInputBar(
                                                theme: theme,
                                                controller: _danmakuController,
                                                focusNode: _danmakuFocusNode,
                                                quickLabels: CoupleCoViewOverlay
                                                    .microReactionBubbles,
                                                selectedQuickLabel:
                                                    selectedBubble,
                                                showQuickLabels:
                                                    !showSpreadSidePane,
                                                enableBackdropBlur: false,
                                                onQuickLabelTap: (label) =>
                                                    _handleCoViewQuickReactionTap(
                                                      currentEntry,
                                                      label,
                                                    ),
                                                onSendDanmaku: (text) =>
                                                    _emitCoViewDanmaku(
                                                      currentEntry,
                                                      text,
                                                    ),
                                              );
                                          return showSpreadSidePane
                                              ? Center(
                                                  child: ConstrainedBox(
                                                    constraints:
                                                        const BoxConstraints(
                                                          maxWidth: 440.0,
                                                        ),
                                                    child: inputBar,
                                                  ),
                                                )
                                              : inputBar;
                                        },
                                      ),
                                    ),
                                  ),
                                if (!hideLowerForKeyboard &&
                                    pairedOrigin != null)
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
                                          6,
                                        ),
                                        child: _buildTimeCurtainPill(
                                          theme: theme,
                                          currentPhoto: currentPhoto,
                                          originPhoto: pairedOrigin,
                                        ),
                                      ),
                                    ),
                                  ),
                                if (!hideLowerForKeyboard &&
                                    entries.length > 1 &&
                                    !isCompactPhoneLandscape)
                                  KeyedSubtree(
                                    key: _filmstripZoneKey,
                                    child: Padding(
                                      padding: EdgeInsets.only(
                                        bottom: showSpreadSidePane
                                            ? math.max(
                                                MediaQuery.paddingOf(
                                                  context,
                                                ).bottom,
                                                8.0,
                                              )
                                            : 4.0,
                                      ),
                                      child: ViewerFilmstripScrubber(
                                        key: const Key(
                                          'viewer_filmstrip_scrubber',
                                        ),
                                        entries: entries,
                                        currentIndex: safeIdx,
                                        theme: theme,
                                        visible: overlayVisible,
                                        pageListenable: _pageController,
                                        pageReader: () {
                                          if (_pageController
                                                      .positions
                                                      .length ==
                                                  1 &&
                                              _pageController
                                                  .position
                                                  .haveDimensions) {
                                            return _pageController.page ??
                                                safeIdx.toDouble();
                                          }
                                          return safeIdx.toDouble();
                                        },
                                        onSelectIndex:
                                            (targetIdx, {required immediate}) {
                                              _jumpToIndexFromFilmstrip(
                                                targetIdx,
                                                immediate: immediate,
                                              );
                                            },
                                        onScrubStateChanged: (scrubbing) {
                                          _isScrubbingFilmstrip = scrubbing;
                                          if (scrubbing) {
                                            _postcardHighlightScope.clearFocus();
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
                                // 平板横屏右侧明信片侧板已展开或弹幕键盘弹出时，左侧隐藏底部信息岛。
                                if (!hideLowerForKeyboard &&
                                    !showSpreadSidePane)
                                  ListenableBuilder(
                                    listenable: _bottomBarInteractionListenable,
                                    builder: (context, _) {
                                      final isVoicePlaying =
                                          _isCurrentVoicePlayingNotifier.value;
                                      final photoVoice = widget.interactionStore
                                          .voiceNoteFor(currentPhoto.id);
                                      final bottomWhispers = widget
                                          .interactionStore
                                          .whispersFor(currentPhoto);
                                      return ViewerBottomOverlayBar(
                                        visible: overlayVisible,
                                        photo: currentPhoto,
                                        whisperCount: bottomWhispers.length,
                                        theme: theme,
                                        flipHintAnimation: _peekController,
                                        hasVoiceNote: photoVoice != null,
                                        isVoicePlaying:
                                            photoVoice != null &&
                                            isVoicePlaying,
                                        showFlipHint: !isWideSpread,
                                        compactLandscape:
                                            isCompactPhoneLandscape,
                                        trailingFavoriteSlot:
                                            _buildUnifiedFavoriteHeartButton(
                                              photo: currentPhoto,
                                              theme: theme,
                                              coupleStore: coupleStore,
                                              albumId:
                                                  currentEntry.album.albumId,
                                            ),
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
                                        onFlipToBackTap: isWideSpread
                                            ? () => setState(
                                                () =>
                                                    _spreadSidePaneCollapsed =
                                                        false,
                                              )
                                            : () => _snapFlipTo(true),
                                      );
                                    },
                                  ),
                              ],
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),

              // 6. 独立方向锁胶囊：仅保留给纯净态物理旋屏瞬间 2.5s 轻提示（展开态已全部收入顶栏单行）
              if ((isWideSpread || !_isFlipped) &&
                  !_isPopping &&
                  !_showOverlay &&
                  _showPureRotationHint)
                Positioned(
                  top: MediaQuery.paddingOf(context).top + 10.0,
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

              // 7. 真·绝对纯净模式：静止态零黑圆点；仅实况/留声播放瞬间居中柔和指示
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
                            listenable: _purePlaybackListenable,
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

              // 8. 同屏 Follower 等待伴侣照片落盘的温和居中提示（含 8s 超时回退与手动出口）
              if (_coViewingEnabled &&
                  isCouplePaired &&
                  _waitingSyncCoViewPhotoId != null &&
                  !_isPopping)
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: !_coViewSyncTimedOut,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: Container(
                          key: const Key('viewer_coview_syncing_hint'),
                          padding: _coViewSyncTimedOut
                              ? const EdgeInsets.fromLTRB(16, 14, 16, 12)
                              : const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 10,
                                ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(
                              _coViewSyncTimedOut ? 20 : 999,
                            ),
                            color: theme.glassFillElevated,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: 0.7,
                            ),
                            boxShadow: theme.opticalCardShadows(compact: true),
                          ),
                          child: _coViewSyncTimedOut
                              ? ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 320,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: <Widget>[
                                          Icon(
                                            Icons.cloud_off_rounded,
                                            size: 16,
                                            color: theme.accent,
                                          ),
                                          const SizedBox(width: 8),
                                          Flexible(
                                            child: Text(
                                              '照片传输较慢或伴侣已离线',
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: ThemeTypography.metaStyle(
                                                color: theme.textPrimary,
                                                fontSize: 12.6,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 10),
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 6,
                                        alignment: WrapAlignment.center,
                                        children: <Widget>[
                                          Semantics(
                                            button: true,
                                            excludeSemantics: true,
                                            label: '重新同步伴侣照片',
                                            child: SpringPressable(
                                              key: const Key(
                                                'viewer_coview_retry_sync_btn',
                                              ),
                                              onTap: () {
                                                final waitingId =
                                                    _waitingSyncCoViewPhotoId;
                                                if (waitingId == null) return;
                                                _startCoViewWaitingForPhoto(
                                                  waitingId,
                                                  forceRestart: true,
                                                );
                                                unawaited(
                                                  coupleStore
                                                      .syncNow()
                                                      .catchError(
                                                        (Object _) =>
                                                            const CoupleSyncRunSummary(
                                                              executed: false,
                                                            ),
                                                      ),
                                                );
                                                final latestCoState =
                                                    coupleStore.coViewState;
                                                if (latestCoState != null &&
                                                    latestCoState.isFollowing &&
                                                    latestCoState
                                                            .leaderDeviceId !=
                                                        coupleStore
                                                            .myDeviceId) {
                                                  _followRemoteCoViewTarget(
                                                    latestCoState,
                                                    coupleStore,
                                                  );
                                                }
                                              },
                                              borderRadius: 999,
                                              rippleColor: theme.accent,
                                              child: ConstrainedBox(
                                                constraints:
                                                    const BoxConstraints(
                                                      minHeight: 40,
                                                    ),
                                                child: Container(
                                                  alignment: Alignment.center,
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 14,
                                                        vertical: 8,
                                                      ),
                                                  decoration: BoxDecoration(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          999,
                                                        ),
                                                    color:
                                                        theme.controlActiveBg,
                                                  ),
                                                  child: Text(
                                                    '重新同步',
                                                    style:
                                                        ThemeTypography.metaStyle(
                                                          color: theme
                                                              .controlActiveFg,
                                                          fontSize: 12.2,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                        ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                          Semantics(
                                            button: true,
                                            excludeSemantics: true,
                                            label: '退出同屏继续自主浏览',
                                            child: SpringPressable(
                                              key: const Key(
                                                'viewer_coview_continue_solo_btn',
                                              ),
                                              onTap: () => _exitCoViewing(
                                                currentEntry,
                                              ),
                                              borderRadius: 999,
                                              rippleColor: theme.accent,
                                              child: ConstrainedBox(
                                                constraints:
                                                    const BoxConstraints(
                                                      minHeight: 40,
                                                    ),
                                                child: Container(
                                                  alignment: Alignment.center,
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 14,
                                                        vertical: 8,
                                                      ),
                                                  decoration: BoxDecoration(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          999,
                                                        ),
                                                    color:
                                                        theme.surfaceSecondary,
                                                    border: Border.all(
                                                      color:
                                                          theme.cardBorderColor,
                                                      width: 0.7,
                                                    ),
                                                  ),
                                                  child: Text(
                                                    '继续自主浏览',
                                                    style:
                                                        ThemeTypography.metaStyle(
                                                          color:
                                                              theme.textPrimary,
                                                          fontSize: 12.2,
                                                          fontWeight:
                                                              FontWeight.w500,
                                                        ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                )
                              : Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 1.8,
                                        color: theme.accent,
                                      ),
                                    ),
                                    const SizedBox(width: 9),
                                    Text(
                                      '正在同步 Ta 正在看的照片…',
                                      style: ThemeTypography.metaStyle(
                                        color: theme.textPrimary,
                                        fontSize: 12.2,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ),
                        ),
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
              statusBarBrightness: theme.isLight
                  ? Brightness.light
                  : Brightness.dark,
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
                          final double frac =
                              (livePage - firstIdx).clamp(0.0, 1.0);
                          final AdaptivePhotoTheme liveBgTheme =
                              firstIdx == nextIdx
                              ? _resolveViewerTheme(entries[firstIdx].photo)
                              : AdaptivePhotoTheme.lerp(
                                  _resolveViewerTheme(entries[firstIdx].photo),
                                  _resolveViewerTheme(entries[nextIdx].photo),
                                  frac,
                                );
                          final bool isActivelyPaging =
                              (livePage - livePage.round()).abs() > 0.002 ||
                              _isScrubbingFilmstrip;
                          // 翻页/滑条期间停跑全屏 GLSL，改用零开销原生渐变底确保 120Hz 零掉帧；
                          // 静止态保留质感流光且彻底停用 30Hz 陀螺仪重绘（tiltListenable: null）。
                          if (isActivelyPaging) {
                            return DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: <Color>[
                                    liveBgTheme.canvasBase,
                                    liveBgTheme.surfaceSecondary,
                                  ],
                                ),
                              ),
                            );
                          }
                          return SilkShaderCanvas(
                            theme: liveBgTheme,
                            animate: false,
                            tiltListenable: null,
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
                          if (isWideSpread)
                            TweenAnimationBuilder<double>(
                              tween: Tween<double>(
                                begin: showSpreadSidePane ? 1.0 : 0.0,
                                end: showSpreadSidePane ? 1.0 : 0.0,
                              ),
                              duration: reduceMotion
                                  ? Duration.zero
                                  : (showSpreadSidePane
                                        ? const Duration(milliseconds: 240)
                                        : const Duration(milliseconds: 210)),
                              curve: Curves.easeOutCubic,
                              builder: (context, widthFactor, sideChild) {
                                if (widthFactor <= 0.01) {
                                  return const SizedBox.shrink();
                                }
                                return ClipRect(
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    widthFactor: widthFactor,
                                    child: sideChild,
                                  ),
                                );
                              },
                              child: SizedBox(
                                key: _wideSpreadBackKey,
                                width: spreadRightWidth,
                                child: mountSpreadSideContent
                                    ? _buildWideSpreadSidePanel(
                                        theme: theme,
                                        entry: currentEntry,
                                        postcardChild: buildBackPostcard(
                                          embeddedSpreadMode: true,
                                        ),
                                      )
                                    : DecoratedBox(
                                        decoration: BoxDecoration(
                                          color: theme.surfacePrimary,
                                          border: Border(
                                            left: BorderSide(
                                              color: theme.cardBorderColor,
                                              width: theme.cardBorderWidth,
                                            ),
                                          ),
                                        ),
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
      ),
    );
  }

  Future<bool> _emitCoViewDanmaku(
    LibraryPhotoEntry entry,
    String text, {
    String styleTag = CoViewDanmaku.defaultStyleTag,
  }) async {
    final coupleStore = widget.coupleSpaceStore;
    if (coupleStore == null ||
        !coupleStore.isPaired ||
        !_isEntryCoViewDeliverable(coupleStore, entry)) {
      return false;
    }
    return coupleStore.emitCoViewDanmaku(
      text: text,
      photoId: entry.photo.id,
      albumId: entry.album.albumId,
      styleTag: styleTag,
    );
  }

  void _handleCoViewQuickReactionTap(LibraryPhotoEntry entry, String label) {
    if (_selectedCoViewBubbleNotifier.value != label) {
      _selectedCoViewBubbleNotifier.value = label;
    }
    unawaited(
      _emitCoViewDanmaku(
        entry,
        label,
        styleTag: label == CoViewDanmakuStage.heartToken
            ? 'heart'
            : CoViewDanmaku.defaultStyleTag,
      ),
    );
  }

  void _exitCoViewing(LibraryPhotoEntry entry) {
    if (_danmakuFocusNode.hasFocus) {
      _danmakuFocusNode.unfocus();
    }
    _clearCoViewWaitingState(updateState: false);
    final coupleStore = widget.coupleSpaceStore;
    if (coupleStore != null && coupleStore.isPaired) {
      final CoViewState? existingState = coupleStore.coViewState;
      final bool isFollowerOfPartnerSession =
          existingState != null &&
          existingState.isFollowing &&
          existingState.leaderDeviceId.trim().isNotEmpty &&
          existingState.leaderDeviceId != coupleStore.myDeviceId;
      if (isFollowerOfPartnerSession) {
        unawaited(coupleStore.leaveCoViewAsFollower());
      } else {
        unawaited(
          coupleStore.broadcastCoViewState(
            sessionId: existingState?.sessionId ?? _coViewSessionId,
            activeAlbumId: entry.album.albumId,
            activePhotoId: entry.photo.id,
            isFollowing: false,
          ),
        );
      }
    }
    if (mounted) {
      setState(() {
        _coViewingEnabled = false;
        _waitingSyncCoViewPhotoId = null;
        _coViewSyncTimedOut = false;
      });
    }
  }

  void _toggleCoViewing(LibraryPhotoEntry entry) {
    final coupleStore = widget.coupleSpaceStore;
    if (coupleStore == null || !coupleStore.isPaired) return;
    HapticsService.instance.trigger(HapticCue.lightTap);
    final next = !_coViewingEnabled;
    if (!next) {
      _exitCoViewing(entry);
      return;
    }

    // 第 5 刀：若检测到伴侣已有活跃同屏，默认以 Follower 加入并自动跨相册定位到对方当前照片，绝不无条件抢占 Leader！
    final CoViewState? existing = coupleStore.coViewState;
    final bool partnerHasActiveSession =
        existing != null &&
        existing.isFollowing &&
        existing.activePhotoId.trim().isNotEmpty &&
        existing.leaderDeviceId.trim().isNotEmpty &&
        existing.leaderDeviceId != coupleStore.myDeviceId;

    if (!partnerHasActiveSession &&
        !_isEntryCoViewDeliverable(coupleStore, entry)) {
      if (mounted) {
        GlassToast.show(
          context,
          '私享、暗室或已隐藏照片暂不支持双人同屏',
          theme: _resolveViewerTheme(entry.photo),
          icon: Icons.lock_outline_rounded,
        );
      }
      return;
    }

    setState(() {
      _coViewingEnabled = true;
      if (!_showOverlay) {
        _showOverlay = true;
      }
    });

    if (partnerHasActiveSession) {
      _followRemoteCoViewTarget(existing, coupleStore);
      // P1-6: Follower 加入伴侣同屏会话时主动回发参与信号，让 Leader 端实时显示「2 人同屏」。
      unawaited(coupleStore.joinCoViewAsFollower(existing));
      return;
    }

    unawaited(
      coupleStore.broadcastCoViewState(
        sessionId: existing?.sessionId ?? _coViewSessionId,
        activeAlbumId: entry.album.albumId,
        activePhotoId: entry.photo.id,
        isFollowing: true,
      ),
    );
  }

  String _exchangeVoiceRecordTargetKey(String photoId) =>
      'photo_exchange_rec_$photoId';

  Future<void> _handleToggleCoupleExchangeVoiceRecord({
    required CoupleSpaceStore coupleStore,
    required AdaptivePhotoTheme theme,
    required PhotoItem photo,
    String? albumId,
  }) async {
    if (_exchangeVoiceBusy) return;
    _exchangeVoiceBusy = true;
    try {
      final service = VoiceNoteService.instance;
      final recKey = _exchangeVoiceRecordTargetKey(photo.id);
      final recState = service.recordStateNotifier.value;
      final myName = coupleStore.space.me?.displayName.trim().isNotEmpty == true
          ? coupleStore.space.me!.displayName.trim()
          : widget.libraryStore.soloDisplayName();

      if (recState.isRecording && recState.activeTargetKey == recKey) {
        final stopRes = await service.stopRecording(authorLabel: myName);
        if (!mounted) return;
        if (!stopRes.ok || stopRes.note == null) {
          final message = switch (stopRes.errorCode) {
            'too_short' => '留声不足 1 秒，请多说一句再保存',
            'unsupported' => '当前环境暂不支持离线留声录制',
            _ => '留声保存未完成，请重试',
          };
          GlassToast.show(
            context,
            message,
            theme: theme,
            icon: Icons.mic_off_outlined,
          );
          return;
        }
        final savedNote = stopRes.note!;
        _handleSavePhotoVoiceNote(photo, savedNote);
        final resolvedAlbumId = (albumId ?? '').trim();
        String? savedOpId;
        // P1-1: 优先走 CoupleLibraryBridge.attachVoiceNoteAndSync 统一完成加密上传/离线补传队列与交换日记写入。
        if (coupleStore.onAttachVoiceNoteAndSync != null &&
            resolvedAlbumId.isNotEmpty) {
          await coupleStore.onAttachVoiceNoteAndSync!(
            albumId: resolvedAlbumId,
            photoId: photo.id,
            voiceFileName: savedNote.voiceFileName,
            durationMs: savedNote.durationMs,
            waveformBars: savedNote.waveformBars,
            recordedAtMs: savedNote.recordedAtMs,
            authorLabel: savedNote.authorLabel,
          );
        } else {
          final diaryRes = await coupleStore.appendExchangeDiary(
            photoId: photo.id,
            albumId: albumId,
            text: '',
            voiceBlobHash: savedNote.voiceFileName,
            voiceDurationMs: savedNote.durationMs,
            waveformBars: savedNote.waveformBars,
          );
          savedOpId = diaryRes.opId;
        }
        if (!mounted) return;
        final String voiceNotice = resolveExchangeDiarySaveNotice(
          store: coupleStore,
          photoId: photo.id,
          albumId: albumId,
          opId: savedOpId,
          isVoice: true,
          voiceUploadPending:
              coupleStore.onIsVoiceUploadPending?.call(
                savedNote.voiceFileName,
              ) ??
              true,
        );
        GlassToast.show(
          context,
          voiceNotice,
          theme: theme,
          icon: Icons.graphic_eq_rounded,
        );
        return;
      }

      if (recState.isRecording) {
        await service.cancelRecording();
      }
      if (_motionState.value.isLivePlaying) {
        _stopLivePhotoPlayback();
      }
      var granted = await service.checkPermission();
      if (!granted) {
        granted = await service.requestPermission();
      }
      if (!mounted) return;
      if (!granted) {
        GlassToast.show(
          context,
          '请先授予麦克风权限后再录制语音留声',
          theme: theme,
          icon: Icons.mic_off_outlined,
        );
        return;
      }
      final startRes = await service.startRecording(
        targetKey: recKey,
        authorLabel: myName,
      );
      if (!mounted) return;
      if (!startRes.ok) {
        final msg = startRes.errorCode == 'unsupported'
            ? '当前环境暂不支持离线留声录制'
            : '无法启动麦克风录音，请稍后重试';
        GlassToast.show(
          context,
          msg,
          theme: theme,
          icon: Icons.mic_off_outlined,
        );
        return;
      }
      GlassToast.show(
        context,
        '开始录音 · 再次点击停止按钮保存并同步',
        theme: theme,
        icon: Icons.mic_rounded,
      );
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '语音留声操作未完成，请稍后重试',
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      _exchangeVoiceBusy = false;
    }
  }

  Future<bool> _handlePlayCoupleExchangeVoiceEntry({
    required ExchangeDiaryEntry entry,
    required AdaptivePhotoTheme theme,
  }) async {
    final service = VoiceNoteService.instance;
    final fileName = entry.voiceBlobHash.trim();
    if (!VoiceNoteAttachment.isValidFileName(fileName)) {
      if (mounted) {
        GlassToast.show(
          context,
          '这段远端留声音频暂未落盘，稍后同步完成即可聆听',
          theme: theme,
          icon: Icons.graphic_eq_rounded,
        );
      }
      return false;
    }

    if (_motionState.value.isLivePlaying) {
      _stopLivePhotoPlayback();
    }
    final targetKey = 'photo_exchange_play_${entry.entryId}';
    // P1-1: 播放远端交换日记语音前，若本地尚未落盘则先触发桥接层下载并解密远端语音 Blob。
    final existingLocalBytes = await service.readVoiceFileBytes(fileName);
    if (!mounted) return false;
    if ((existingLocalBytes == null || existingLocalBytes.isEmpty) &&
        widget.coupleSpaceStore?.onEnsureSyncedVoiceNoteLocal != null) {
      final cipherSha = entry.voiceCipherSha256.trim();
      final bool fetchedLocal =
          await widget.coupleSpaceStore!.onEnsureSyncedVoiceNoteLocal!(
            voiceFileName: fileName,
            voiceCipherSha256: cipherSha.isNotEmpty ? cipherSha : null,
          );
      if (!mounted) return false;
      if (!fetchedLocal) {
        GlassToast.show(
          context,
          '这段远端留声音频暂未同步到本地，请确认双方已连线后重试',
          theme: theme,
          icon: Icons.volume_off_outlined,
        );
        return false;
      }
    }
    final attachment = VoiceNoteAttachment(
      voiceFileName: fileName,
      durationMs: entry.voiceDurationMs,
      waveformBars: VoiceNoteAttachment.normalizeWaveform(entry.waveformBars),
      recordedAtMs: entry.createdAtMs,
    );
    _viewerVoiceSessionRequested = true;
    final int baselineOutcomeSeq = service.lastPlaybackOutcome?.sequence ?? 0;
    final started = await service.play(attachment, targetKey: targetKey);
    if (!started) {
      if (mounted) {
        GlassToast.show(
          context,
          '这段远端留声音频暂未同步到本地，请确认双方已连线后重试',
          theme: theme,
          icon: Icons.volume_off_outlined,
        );
      }
      return false;
    }

    final prevCompleter = _activeExchangeVoiceCompleter;
    if (prevCompleter != null && !prevCompleter.isCompleted) {
      prevCompleter.complete(false);
    }
    final completer = Completer<bool>();
    _activeExchangeVoiceCompleter = completer;

    int maxObservedPositionMs = 0;
    int effectiveDurationMs = math.max(0, entry.voiceDurationMs);
    bool listenedQualified = false;
    bool terminatedWithError = false;
    Timer? guardTimer;

    int currentThresholdMs() =>
        computeExchangeVoiceListenedThresholdMs(effectiveDurationMs);

    void completeOnce(bool qualified) {
      if (!completer.isCompleted) {
        completer.complete(qualified);
      }
    }

    bool matchesThisSessionOutcome(VoicePlaybackOutcome? outcome) {
      if (outcome == null || outcome.sequence <= baselineOutcomeSeq) {
        return false;
      }
      final String? outcomeTarget = outcome.activeTargetKey?.trim();
      if (outcomeTarget != null &&
          outcomeTarget.isNotEmpty &&
          outcomeTarget != targetKey) {
        return false;
      }
      final String? outcomeFile = outcome.voiceFileName?.trim();
      if (outcomeFile != null &&
          outcomeFile.isNotEmpty &&
          outcomeFile != fileName) {
        return false;
      }
      return true;
    }

    void consumeOutcomeIfMatched() {
      if (completer.isCompleted) return;
      final outcome = service.lastPlaybackOutcomeNotifier.value;
      if (!matchesThisSessionOutcome(outcome)) return;
      final VoicePlaybackOutcome matched = outcome!;
      if (matched.durationMs > 0) {
        effectiveDurationMs = matched.durationMs;
      }
      if (matched.positionMs > maxObservedPositionMs) {
        maxObservedPositionMs = matched.positionMs;
      }
      switch (matched.kind) {
        case VoicePlaybackTerminalKind.error:
          terminatedWithError = true;
          listenedQualified = false;
          if (mounted) {
            GlassToast.show(
              context,
              '语音播放异常，请稍后重试',
              theme: theme,
              icon: Icons.volume_off_outlined,
            );
          }
          completeOnce(false);
          break;
        case VoicePlaybackTerminalKind.completed:
          if (!terminatedWithError &&
              (matched.errorCode == null || matched.errorCode!.isEmpty)) {
            listenedQualified = true;
          }
          completeOnce(!terminatedWithError && listenedQualified);
          break;
        case VoicePlaybackTerminalKind.stopped:
          if (!terminatedWithError &&
              maxObservedPositionMs >= currentThresholdMs()) {
            listenedQualified = true;
          }
          completeOnce(!terminatedWithError && listenedQualified);
          break;
        case VoicePlaybackTerminalKind.none:
          break;
      }
    }

    void onPlaybackUpdate() {
      if (completer.isCompleted) return;
      consumeOutcomeIfMatched();
      if (completer.isCompleted) return;

      final pb = service.playbackStateNotifier.value;
      final bool isSameSession =
          pb.activeTargetKey == targetKey && pb.playingFileName == fileName;
      if (isSameSession) {
        if (pb.durationMs > 0) {
          effectiveDurationMs = pb.durationMs;
        }
        if (pb.positionMs > maxObservedPositionMs) {
          maxObservedPositionMs = pb.positionMs;
        }
        if (!terminatedWithError &&
            maxObservedPositionMs >= currentThresholdMs()) {
          listenedQualified = true;
        }
      }
      if (!mounted || !pb.isPlaying || !isSameSession) {
        completeOnce(!terminatedWithError && listenedQualified);
      }
    }

    service.lastPlaybackOutcomeNotifier.addListener(consumeOutcomeIfMatched);
    service.playbackStateNotifier.addListener(onPlaybackUpdate);
    final timeoutMs = math.max(2500, entry.voiceDurationMs + 2500);
    guardTimer = Timer(Duration(milliseconds: timeoutMs), () {
      completeOnce(!terminatedWithError && listenedQualified);
    });
    onPlaybackUpdate();
    try {
      return await completer.future;
    } finally {
      guardTimer.cancel();
      service.lastPlaybackOutcomeNotifier.removeListener(
        consumeOutcomeIfMatched,
      );
      service.playbackStateNotifier.removeListener(onPlaybackUpdate);
      if (identical(_activeExchangeVoiceCompleter, completer)) {
        _activeExchangeVoiceCompleter = null;
      }
      _syncCurrentVoicePlaying();
    }
  }

  /// V11.0 已配对双人明信片交换日记面板容器（单人未配对或私享/未揭晓惊喜图不调用，保持原明信片零改动）。
  Widget _buildCoupleExchangePostcard({
    required CoupleSpaceStore coupleStore,
    required AdaptivePhotoTheme theme,
    required LibraryPhotoEntry entry,
    required PhotoItem photo,
    required bool embeddedSpreadMode,
    required bool isPanelVisible,
  }) {
    final double topPad = embeddedSpreadMode
        ? 8.0
        : MediaQuery.paddingOf(context).top + 10.0;
    final recTargetKey = _exchangeVoiceRecordTargetKey(photo.id);
    final legacyVoiceTargetKey = _voiceTargetKeyFor(photo.id);

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () {
        if (_postcardHighlightScope.isFocusing) {
          _postcardHighlightScope.clearFocus();
        }
      },
      child: Container(
        key: const Key('viewer_couple_exchange_postcard'),
        color: theme.surfacePrimary,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (!embeddedSpreadMode)
              MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.25,
                child: Padding(
                  key: _backTopHandleKey,
                  padding: EdgeInsets.fromLTRB(16, topPad, 16, 4),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          '双人交换明信片',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.sectionHeadingStyle(
                            color: theme.textPrimary,
                            fontSize: 15.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Semantics(
                        button: true,
                        excludeSemantics: true,
                        label: '导出精装明信片',
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            _postcardHighlightScope.clearFocus();
                            showPostcardExportSheet(
                              context,
                              entry: entry,
                              libraryStore: widget.libraryStore,
                              interactionStore: widget.interactionStore,
                              theme: theme,
                            );
                          },
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.cardSurfaceBg,
                                  border: Border.all(
                                    color: theme.cardBorderColor,
                                    width: theme.cardBorderWidth,
                                  ),
                                ),
                                child: Text(
                                  '导出明信片',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.accent,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Semantics(
                        button: true,
                        excludeSemantics: true,
                        label: '翻回照片正面',
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _snapFlipTo(false),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.cardSurfaceBg,
                                  border: Border.all(
                                    color: theme.cardBorderColor,
                                    width: theme.cardBorderWidth,
                                  ),
                                ),
                                child: Text(
                                  '翻回照片',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.textPrimary,
                                    fontSize: 11.5,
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
              )
            else
              MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.25,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
                  child: Row(
                    children: <Widget>[
                      const Spacer(),
                      Semantics(
                        button: true,
                        excludeSemantics: true,
                        label: '导出精装明信片',
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            _postcardHighlightScope.clearFocus();
                            showPostcardExportSheet(
                              context,
                              entry: entry,
                              libraryStore: widget.libraryStore,
                              interactionStore: widget.interactionStore,
                              theme: theme,
                            );
                          },
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.cardSurfaceBg,
                                  border: Border.all(
                                    color: theme.cardBorderColor,
                                    width: theme.cardBorderWidth,
                                  ),
                                ),
                                child: Text(
                                  '导出明信片',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.accent,
                                    fontSize: 11.2,
                                    fontWeight: FontWeight.w500,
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
            Expanded(
              child: SingleChildScrollView(
                controller: embeddedSpreadMode ? null : _whisperScrollController,
                physics: !embeddedSpreadMode && _isDraggingFlipDown
                    ? const NeverScrollableScrollPhysics()
                    : const BouncingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                padding: embeddedSpreadMode
                    ? EdgeInsets.only(
                        bottom: MediaQuery.paddingOf(context).bottom,
                      )
                    : EdgeInsets.fromLTRB(
                        14,
                        6,
                        14,
                        MediaQuery.paddingOf(context).bottom + 20,
                      ),
                child: AnimatedBuilder(
                  animation: _exchangePostcardListenable,
                  builder: (context, _) {
                    final legacyWhispers =
                        widget.interactionStore.whispersFor(photo);
                    final legacyVoice =
                        widget.interactionStore.voiceNoteFor(photo.id);
                    final pb =
                        VoiceNoteService.instance.playbackStateNotifier.value;
                    final rec =
                        VoiceNoteService.instance.recordStateNotifier.value;
                    final bool isLegacyPlaying =
                        legacyVoice != null &&
                        pb.isPlaying &&
                        pb.activeTargetKey == legacyVoiceTargetKey &&
                        pb.playingFileName == legacyVoice.voiceFileName;
                    final bool isRecordingExchangeVoice =
                        rec.isRecording && rec.activeTargetKey == recTargetKey;

                    return CouplePostcardExchangePanel(
                      key: const Key('viewer_couple_exchange_panel'),
                      store: coupleStore,
                      theme: theme,
                      photoId: photo.id,
                      albumId: entry.album.albumId,
                      embeddedSpreadMode: embeddedSpreadMode,
                      isPanelVisible: isPanelVisible,
                      highlightScopeController: _postcardHighlightScope,
                      inputBarZoneKey: _backInputZoneKey,
                      legacyWhispers: legacyWhispers,
                      legacyVoiceNote: legacyVoice,
                      isLegacyVoicePlaying: isLegacyPlaying,
                      onToggleLegacyVoice: legacyVoice == null
                          ? null
                          : () => unawaited(_toggleCurrentPhotoVoice(photo)),
                      isRecordingVoice: isRecordingExchangeVoice,
                      useSimulatedPlaybackFallback: false,
                      onRecordVoice: () =>
                          _handleToggleCoupleExchangeVoiceRecord(
                            coupleStore: coupleStore,
                            theme: theme,
                            photo: photo,
                            albumId: entry.album.albumId,
                          ),
                      onPlayVoiceEntry: (voiceEntry) =>
                          _handlePlayCoupleExchangeVoiceEntry(
                            entry: voiceEntry,
                            theme: theme,
                          ),
                      onStopVoice: () =>
                          unawaited(VoiceNoteService.instance.stopPlayback()),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// V11.0 平板横屏右侧纯色对开侧板：顶部轻切换「明信片手记 / EXIF 参数」，支持一键收起。
  Widget _buildWideSpreadSidePanel({
    required AdaptivePhotoTheme theme,
    required LibraryPhotoEntry entry,
    required Widget postcardChild,
  }) {
    final double topInset = MediaQuery.paddingOf(context).top;
    return DecoratedBox(
      key: const Key('viewer_wide_spread_side_panel'),
      decoration: BoxDecoration(
        color: theme.surfacePrimary,
        border: Border(
          left: BorderSide(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // 原生暗房检查器顶栏：最小高度 topInset + 54.0 与左侧 ViewerTopOverlayBar 中心齐平，
          // 限幅文本缩放并解除死高防止 1.5x–2.0x 大字溢出，收起按钮外热区达标 44×44dp。
          MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.2,
            child: Container(
              constraints: BoxConstraints(minHeight: topInset + 54.0),
              padding: EdgeInsets.fromLTRB(18, topInset + 5, 10, 5),
              color: theme.surfacePrimary,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Container(
                        padding: const EdgeInsets.all(2.5),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.cardSurfaceBg,
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            _buildSpreadSideTabChip(
                              key: const Key('viewer_spread_tab_postcard'),
                              label: '明信片手记',
                              active:
                                  _spreadSideTab ==
                                  _ViewerSpreadSideTab.postcard,
                              theme: theme,
                              onTap: () {
                                if (_spreadSideTab ==
                                    _ViewerSpreadSideTab.postcard) {
                                  return;
                                }
                                HapticsService.instance.trigger(
                                  HapticCue.lightTap,
                                );
                                setState(
                                  () => _spreadSideTab =
                                      _ViewerSpreadSideTab.postcard,
                                );
                              },
                            ),
                            _buildSpreadSideTabChip(
                              key: const Key('viewer_spread_tab_exif'),
                              label: 'EXIF 参数',
                              active:
                                  _spreadSideTab == _ViewerSpreadSideTab.exif,
                              theme: theme,
                              onTap: () {
                                if (_spreadSideTab ==
                                    _ViewerSpreadSideTab.exif) {
                                  return;
                                }
                                _postcardHighlightScope.clearFocus();
                                HapticsService.instance.trigger(
                                  HapticCue.lightTap,
                                );
                                setState(() {
                                  _spreadSideTab = _ViewerSpreadSideTab.exif;
                                  _hasOpenedSpreadExifTab = true;
                                });
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  _buildUnifiedFavoriteHeartButton(
                    photo: entry.photo,
                    theme: theme,
                    coupleStore: widget.coupleSpaceStore,
                    albumId: entry.album.albumId,
                  ),
                  const SizedBox(width: 4),
                  Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: '收起侧栏',
                    child: SpringPressable(
                      key: const Key('viewer_spread_collapse_btn'),
                      onTap: () {
                        _postcardHighlightScope.clearFocus();
                        HapticsService.instance.trigger(HapticCue.lightTap);
                        setState(() => _spreadSidePaneCollapsed = true);
                      },
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        child: Center(
                          child: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: theme.surfaceSecondary.withValues(
                                alpha: theme.isLight ? 0.65 : 0.72,
                              ),
                            ),
                            child: Center(
                              child: Icon(
                                Icons.keyboard_double_arrow_right_rounded,
                                size: 18,
                                color: theme.textSecondary,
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
          Expanded(
            child: IndexedStack(
              index: _spreadSideTab == _ViewerSpreadSideTab.postcard ? 0 : 1,
              children: <Widget>[
                postcardChild,
                if (_hasOpenedSpreadExifTab ||
                    _spreadSideTab == _ViewerSpreadSideTab.exif)
                  KeyedSubtree(
                    key: const Key('viewer_spread_exif_panel'),
                    child: ListenableBuilder(
                      listenable: widget.interactionStore,
                      builder: (context, _) {
                        return ViewerExifDarkroomSheet(
                          key: ValueKey<String>(entry.photo.id),
                          entry: entry,
                          theme: theme,
                          whispers: widget.interactionStore.whispersFor(
                            entry.photo,
                          ),
                          voiceNote: widget.interactionStore.voiceNoteFor(
                            entry.photo.id,
                          ),
                          hdrActive:
                              ViewerDisplayController.currentColorMode !=
                              'default',
                          embeddedSpreadMode: true,
                          onCalibrateTakenAt: (calibratedDateTime) =>
                              _handleCalibratePhotoTakenAt(
                                entry,
                                theme,
                                calibratedDateTime,
                              ),
                          onColorSwatchTap: (swatch) =>
                              _handleDarkroomColorSwatchTap(swatch, theme),
                        );
                      },
                    ),
                  )
                else
                  const SizedBox.shrink(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSpreadSideTabChip({
    required Key key,
    required String label,
    required bool active,
    required AdaptivePhotoTheme theme,
    required VoidCallback onTap,
  }) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    return Semantics(
      button: true,
      selected: active,
      excludeSemantics: true,
      label: label,
      child: GestureDetector(
        key: key,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: active ? theme.controlActiveBg : Colors.transparent,
          ),
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: ThemeTypography.metaStyle(
              fontSize: 11.8,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: active ? theme.controlActiveFg : theme.textSecondary,
            ),
          ),
        ),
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
            _postcardHighlightScope.resetForScope();
            _pruneGestureKeysWindow(entries, index);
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
            _livePhotoContentRectNotifier.value = null;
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
              if (_pinNoteModeActive) {
                _pinNoteModeActive = false;
              }
            });
            _syncZoomHandle(index);
            _syncCurrentVoicePlaying();
            _precacheNeighbors(index);
            _scheduleAutoPlayCurrentLivePhoto();
            final coupleStore = widget.coupleSpaceStore;
            if (_coViewingEnabled &&
                coupleStore != null &&
                coupleStore.isPaired &&
                index >= 0 &&
                index < entries.length) {
              final nextEntry = entries[index];
              if (_applyingRemoteCoViewPhotoId == nextEntry.photo.id) {
                _applyingRemoteCoViewPhotoId = null;
              } else if (_isEntryCoViewDeliverable(coupleStore, nextEntry)) {
                final existingCoState = coupleStore.coViewState;
                final bool isCurrentLeader =
                    existingCoState == null ||
                    !existingCoState.isFollowing ||
                    existingCoState.leaderDeviceId == coupleStore.myDeviceId;
                if (isCurrentLeader) {
                  unawaited(
                    coupleStore.broadcastCoViewState(
                      sessionId: existingCoState?.sessionId ?? _coViewSessionId,
                      activeAlbumId: nextEntry.album.albumId,
                      activePhotoId: nextEntry.photo.id,
                    ),
                  );
                }
              }
            }
          },
          itemBuilder: (context, index) {
            final photo = entries[index].photo;
            final thumbProvider = widget.thumbnailProviders[photo.id];
            final gestureKey = _gestureKeys.putIfAbsent(
              photo.id,
              () => GlobalKey<ExtendedImageGestureState>(),
            );

            final bool isSyncBlob =
                PhotoImageProviders.extractSyncBlobKey(photo.assetPath) != null;

            Widget buildExtendedImage(
              ImageProvider imageProvider, {
              int replayGen = 0,
              FilterQuality filterQuality = FilterQuality.medium,
              String syncBlobKey = '',
            }) {
              final bool blobPending =
                  isSyncBlob &&
                  PhotoImageProviders.resolveEffectivePath(
                    photo.assetPath,
                  ).startsWith(PhotoImageProviders.syncBlobScheme);
              return ExtendedImage(
                key: ValueKey<String>(
                  replayGen == 0 && syncBlobKey.isEmpty
                      ? 'viewer_img_${photo.id}'
                      : 'viewer_img_${photo.id}_${replayGen}_$syncBlobKey',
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
                // V11.5：跟随 `viewerDoubleTapZooms`（默认 true：落点 1.0x ↔ 2.5x 精准缩放）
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
                      if (thumbProvider != null && !blobPending) {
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
                      if (blobPending) {
                        return Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: theme.accent,
                                ),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                '正在同步原图…',
                                style: AppTheme.captionLightStyle.copyWith(
                                  color: theme.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        );
                      }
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

            Widget buildImageForCurrentRevision(String syncBlobKey) {
              if (photo.isAnimatedImage) {
                return ListenableBuilder(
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
                      syncBlobKey: syncBlobKey,
                    );
                  },
                );
              }
              final baseImage = ValueListenableBuilder<bool>(
                valueListenable: _isHighZoomNotifier,
                builder: (context, isHighZoom, _) {
                  final bool useSharpZoom =
                      isHighZoom && index == _currentIndex;
                  final ImageProvider provider = useSharpZoom
                      ? PhotoImageProviders.fullZoomable(
                          photo.assetPath,
                          logicalScreenWidth: screenSize.width,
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
                    syncBlobKey: syncBlobKey,
                  );
                },
              );
              if (photo.isLivePhoto && photo.hasLocalMotionVideo) {
                return Stack(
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
              }
              return baseImage;
            }

            final Widget imageWidget = isSyncBlob
                ? ValueListenableBuilder<int>(
                    valueListenable: PhotoImageProviders.syncBlobRevision,
                    builder: (context, _, _) {
                      final String effectivePath =
                          PhotoImageProviders.resolveEffectivePath(
                            photo.assetPath,
                          );
                      final bool pendingBlob = effectivePath.startsWith(
                        PhotoImageProviders.syncBlobScheme,
                      );
                      final String stableBlobKey = pendingBlob
                          ? 'pending'
                          : effectivePath;
                      return AnimatedSwitcher(
                        duration: reduceMotion
                            ? Duration.zero
                            : const Duration(milliseconds: 220),
                        switchInCurve: Curves.easeOutCubic,
                        child: KeyedSubtree(
                          key: ValueKey<String>(
                            'viewer_sync_blob_${photo.id}_$stableBlobKey',
                          ),
                          child: buildImageForCurrentRevision(stableBlobKey),
                        ),
                      );
                    },
                  )
                : buildImageForCurrentRevision('');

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
