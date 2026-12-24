import '../services/sync/lan_coview_back_cue_codec.dart';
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
import '../services/motion_loop_governor.dart';
import '../services/motion_playback_preferences.dart';
import '../services/rituals_store.dart';
import '../services/sound_service.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/media_reference_guard.dart';
import '../services/sync/couple_sync_protocol.dart';
import '../widgets/co_view_voice_sync_bar.dart';
import '../widgets/co_view_pin_and_heart_burst.dart';
import '../services/tilt_sensor_service.dart';
import '../services/vault_service.dart';
import '../services/vault_store.dart';
import '../services/voice_note_service.dart';
import '../theme/app_motion.dart';
import 'viewer/flip_gesture.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../utils/couple_label_parser.dart';
import '../utils/image_providers.dart';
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
import 'tablet_clock_album_page.dart';
import 'time_curtain_compare_page.dart';
import 'vault_gate_page.dart';
import 'viewer/viewer_display_controller.dart';
import 'viewer/viewer_more_menu_builder.dart';
import 'viewer/viewer_overlay_chrome.dart';
import 'viewer/viewer_postcard_back.dart';
import 'viewer/viewer_delivery_postmark_card.dart';

part 'photo_viewer/photo_viewer_models_part.dart';
part 'photo_viewer/photo_viewer_back_cues.dart';
part 'photo_viewer/photo_viewer_part_01.dart';
part 'photo_viewer/photo_viewer_part_02.dart';
part 'photo_viewer/photo_viewer_part_03.dart';
part 'photo_viewer/photo_viewer_part_04.dart';
part 'photo_viewer/photo_viewer_part_05.dart';
part 'photo_viewer/photo_viewer_part_06.dart';

abstract interface class ViewerThumbnailSource {
  ImageProvider? thumbnailFor(PhotoItem photo);
}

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
    this.coupleLibraryBridge,
    this.initialCoViewing = false,
    this.initialPhotoBack = false,
    this.deliveryLetterId,
  });

  final List<LibraryPhotoEntry> entries;
  final int initialIndex;
  final bool initialPhotoBack;
  final String? deliveryLetterId;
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

  /// V12.4 可选双人图库桥接（用于单图详情真实读取对方保存回执证据）。
  final CoupleLibraryBridge? coupleLibraryBridge;

  /// V11.0 初始是否开启「双人同屏一起翻看」浮层（仅在已配对态生效）。
  final bool initialCoViewing;

  /// O-07：按当前 `ImageCache` 占用率与低内存信号动态计算停稳后的邻页预热窗口与并发上限。
  @visibleForTesting
  static ({int maxNeighbors, int maxConcurrency}) computeNeighborPrecacheBudget({
    required int currentSizeBytes,
    required int maximumSizeBytes,
    required int currentSize,
    required int maximumSize,
    required bool lowMemoryPressure,
  }) {
    if (lowMemoryPressure || maximumSizeBytes <= 24 * 1024 * 1024) {
      return (maxNeighbors: 0, maxConcurrency: 0);
    }
    final double byteRatio =
        currentSizeBytes / math.max(1, maximumSizeBytes);
    final double countRatio = currentSize / math.max(1, maximumSize);
    final double pressure = math.max(byteRatio, countRatio);
    if (pressure >= 0.85) {
      return (maxNeighbors: 0, maxConcurrency: 0);
    }
    if (pressure >= 0.65) {
      return (maxNeighbors: 1, maxConcurrency: 1);
    }
    return (maxNeighbors: 2, maxConcurrency: 2);
  }

  /// O-30：将双击全局落点安全夹紧至当前图片显示矩形内部（不做二次坐标换算，靠边点击不越界）。
  @visibleForTesting
  static Offset clampDoubleTapFocalPoint(
    Offset globalOrigin,
    Rect? boundsRect,
  ) {
    if (boundsRect == null ||
        boundsRect.isEmpty ||
        !boundsRect.left.isFinite ||
        !boundsRect.top.isFinite ||
        !boundsRect.right.isFinite ||
        !boundsRect.bottom.isFinite) {
      return globalOrigin;
    }
    return Offset(
      globalOrigin.dx.clamp(boundsRect.left, boundsRect.right),
      globalOrigin.dy.clamp(boundsRect.top, boundsRect.bottom),
    );
  }

  @override
  State<PhotoViewerPage> createState() => _PhotoViewerPageState();
}

enum _ViewerSpreadSideTab { postcard, exif }

class _PhotoViewerPageState extends State<PhotoViewerPage>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static final ValueNotifier<bool> _neverHideFallback = ValueNotifier<bool>(false);
  static SystemUiMode? _lastAppliedSystemUiMode;
  late final ExtendedPageController _pageController;
  static const int _maxResolvedAspectsCache = 96;
  static const Duration _precacheSettleDelay = Duration(milliseconds: 160);
  final Map<String, GlobalKey<ExtendedImageGestureState>> _gestureKeys =
      <String, GlobalKey<ExtendedImageGestureState>>{};
  final Map<String, double> _resolvedAspects = <String, double>{};

  late final AnimationController _flipController;
  late final AnimationController _peekController;
  late final AnimationController _pullResetController;
  late final AnimationController _doubleTapZoomController;
  VoidCallback? _doubleTapZoomListener;
  int _doubleTapZoomGen = 0;
  final ValueNotifier<_PullTransformState> _pullState =
      ValueNotifier<_PullTransformState>(_PullTransformState.zero);
  final ValueNotifier<bool> _isPullingDownNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _isDraggingFlipUpNotifier = ValueNotifier<bool>(
    false,
  );
  final ValueNotifier<bool> _isDraggingFlipDownNotifier = ValueNotifier<bool>(
    false,
  );
  late final Listenable _dragOrPullHideListenable;
  late final Listenable _flipDragListenable;
  bool _backTiltSensorAttached = false;
  final ValueNotifier<_MotionPlaybackState> _motionState =
      ValueNotifier<_MotionPlaybackState>(_MotionPlaybackState.idle);
  final ValueNotifier<bool> _isZoomedNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _isHighZoomNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _isAppResumedNotifier = ValueNotifier<bool>(true);
  ImageConfiguration _cachedImageConfig = ImageConfiguration.empty;
  late final ValueNotifier<bool> _isRouteHidingNotifier;
  late final Listenable _motionControlListenable;
  StreamSubscription<MotionPlayerEvent>? _motionEventSub;
  final _motionGovernor = MotionLoopGovernor();
  int _previewRestGeneration = 0;
  final _motionPrefs = MotionPlaybackPreferences.instance;
  bool _loopingLive = false;
  bool _previewLive = false;
  bool _loopSleeping = false;
  Timer? _motionFirstFrameFallbackTimer;
  Timer? _motionFadeDisposeTimer;
  int _motionSessionGen = 0;
  late int _motionOwnerToken;
  String? _autoPlayedLivePhotoId;
  String? _liveRetryAttemptedPhotoId;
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
  Map<String, LibraryPhotoEntry?>? _thumbnailSources;

  bool _sameThumbnailMedia(LibraryPhotoEntry a, LibraryPhotoEntry b) =>
      a.album.albumId == b.album.albumId &&
      a.photo.id == b.photo.id &&
      a.photo.assetPath == b.photo.assetPath &&
      a.photo.sha256 == b.photo.sha256 &&
      a.photo.isAnimatedImage == b.photo.isAnimatedImage;

  ImageProvider? _thumbnailForEntry(LibraryPhotoEntry entry) {
    final providers = widget.thumbnailProviders;
    if (providers is ViewerThumbnailSource) {
      return (providers as ViewerThumbnailSource).thumbnailFor(entry.photo);
    }
    if (widget.thumbnailProviders.isEmpty) return null;
    var sources = _thumbnailSources;
    if (sources == null) {
      sources = <String, LibraryPhotoEntry?>{};
      for (final source in widget.entries) {
        final id = source.photo.id;
        if (sources.containsKey(id)) {
          final previous = sources[id];
          if (previous != null && !_sameThumbnailMedia(previous, source)) {
            sources[id] = null;
          }
        } else {
          sources[id] = source;
        }
      }
      _thumbnailSources = sources;
    }
    final source = sources[entry.photo.id];
    if (source == null || !_sameThumbnailMedia(source, entry)) return null;
    return widget.thumbnailProviders[entry.photo.id];
  }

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
  bool _coViewMuted = false;
  late final bool Function(String) _muteCallback = _shouldMute;
  String? _cueSession;
  String? _lastCueId;
  final _reaction = ValueNotifier<CoViewBackCue?>(null);
  Timer? _heartWindow;
  int _heartCount = 0;
  Offset _heartAnchor = Offset.zero;
  String? _heartPhoto;

  String? _sentVoiceId;
  bool _sentPlaying = false;
  String? _remoteVoiceFile;
  final _sharedVoicePlaying = ValueNotifier<bool?>(null);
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
  int _exchangeVoiceOwnerGeneration = 0;
  Completer<bool>? _activeExchangeVoiceCompleter;
  final ValueNotifier<Rect?> _livePhotoContentRectNotifier =
      ValueNotifier<Rect?>(null);
  final MorandiHighlightScopeController _postcardHighlightScope =
      MorandiHighlightScopeController();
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
  int? _sharedFilmstripThumbWidth;
  late bool _followRelocatedEntries;
  int _lastPageDirection = 1;
  int _precacheEpoch = 0;
  int _activePrecacheCount = 0;
  Timer? _precacheSettleTimer;
  bool _isLowMemoryPressure = false;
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
  bool _horizontalPageDrag = false;
  Offset? _pointerStartPos;
  Offset? _flipDragAnchorPos;
  final _flipGesture = FlipGesture();
  CoViewBackCue? _pendingFlip;
  Timer? _pendingFlipTimer;
  bool _flipDragStartedOnBack = false;
  bool _pointerInterruptedFlip = false;
  VelocityTracker? _velocityTracker;
  bool _isPullingDown = false;

  // 双指捏合退出追踪
  bool _pinchStartedUnzoomed = false;
  double _pinchMinScaleReached = 1.0;

  // 长按实况/动图/留声重播状态
  bool _isLongPressReplayingMotion = false;
  bool _isLongPressPlayingVoice = false;
  int _animatedImageReplayGen = 0;
  VoidCallback? _releaseMedia;
  bool _mediaLeaseConfirmed = true;
  bool _pendingDeferredWorkAfterLease = false;

  @override
  void initState() {
    super.initState();
    if (MediaReferenceGuard.hasTrimBarriers) {
      _mediaLeaseConfirmed = false;
      unawaited(
        MediaReferenceGuard.acquireConfirmed().then((release) {
          if (!mounted) {
            release();
            return;
          }
          _releaseMedia = release;
          setState(() => _mediaLeaseConfirmed = true);
          if (_pendingDeferredWorkAfterLease) {
            _pendingDeferredWorkAfterLease = false;
            _startDeferredPostEntranceWork();
          }
        }, onError: (Object error) {
          if (mounted) unawaited(Navigator.of(context).maybePop());
        }),
      );
    } else {
      _releaseMedia = MediaReferenceGuard.acquire();
    }
    _motionOwnerToken = MotionPlayerService.instance.acquireOwnerToken();
    unawaited(_motionPrefs.load());
    _coViewSessionId =
        'coview_${DateTime.now().millisecondsSinceEpoch}';
    _currentIndex = widget.initialIndex.clamp(
      0,
      math.max(0, widget.entries.length - 1),
    );
    final LibraryPhotoEntry? initialEntry = widget.entries.isNotEmpty
        ? widget.entries[_currentIndex]
        : null;
    _sharedFilmstripThumbWidth = initialEntry == null
        ? null
        : PhotoImageProviders.extractGridThumbWidth(
            widget.thumbnailProviders[initialEntry.photo.id],
          );
    MediaReferenceGuard.viewed(initialEntry?.photo.assetPath);
    _coViewingEnabled =
        widget.initialCoViewing &&
        initialEntry != null &&
        _isEntryCoViewDeliverable(widget.coupleSpaceStore, initialEntry);
    _followRelocatedEntries = _resolveFollowRelocatedEntries();
    _pageController = ExtendedPageController(initialPage: _currentIndex);
    _activeAuthor = _extractFirstAuthor(widget.libraryStore.coupleLabel);

    _isFlipped = widget.initialPhotoBack;
    _flipController = AnimationController.unbounded(
      vsync: this,
      value: _isFlipped ? 1.0 : 0.0,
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
    _dragOrPullHideListenable = Listenable.merge(<Listenable>[
      _isPullingDownNotifier,
      _isDraggingFlipUpNotifier,
      _isDraggingFlipDownNotifier,
    ]);
    _flipDragListenable = Listenable.merge(<Listenable>[
      _isDraggingFlipUpNotifier,
      _isDraggingFlipDownNotifier,
    ]);
    _bottomDanmakuListenable = Listenable.merge(<Listenable>[
      _isPullingDownNotifier,
      _isDraggingFlipUpNotifier,
      _isDraggingFlipDownNotifier,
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

  @override
  void didUpdateWidget(covariant PhotoViewerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.entries, widget.entries)) _thumbnailSources = null;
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
      _applyRouteHidingState(hiding);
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
    _cachedImageConfig = createLocalImageConfiguration(context);
    _attachRouteEntranceObserver();
    if (ModalRoute.isCurrentOf(context) == false ||
        (AppMotion.reduceMotionOf(context) && (_loopingLive || _previewLive))) {
      _stopLivePhotoPlayback();
    }
    _syncBackTiltSensorSubscription();
    final Orientation nextOrientation = MediaQuery.orientationOf(context);
    if (_lastKnownOrientation != null &&
        _lastKnownOrientation != nextOrientation) {
      if (!_showOverlay && !_isFlipped && !_isPopping) {
        _triggerPureRotationHint();
      }
    }
    _lastKnownOrientation = nextOrientation;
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
      _clearPendingFlip();
      _clearReactions();
      _stopLivePhotoPlayback();
      _stopViewerVoiceSession();
    }
    _syncBackTiltSensorSubscription();
  }

  @override
  void didHaveMemoryPressure() {
    _isLowMemoryPressure = true;
    _precacheSettleTimer?.cancel();
    _precacheSettleTimer = null;
    _precacheEpoch++;
    _precacheQueue.clear();
    _cancelPendingPrecacheStreams();
    final activeId = _currentPhotoOrNull()?.id;
    if (_resolvedAspects.length > 8) {
      final activeRatio = activeId != null ? _resolvedAspects[activeId] : null;
      _resolvedAspects.clear();
      if (activeId != null && activeRatio != null) {
        _resolvedAspects[activeId] = activeRatio;
      }
    }
    super.didHaveMemoryPressure();
  }

  @override
  void dispose() {
    _clearPendingFlip();
    _releaseMedia?.call();
    _releaseMedia = null;
    _flipPeekTimer?.cancel();
    _doubleTapZoomCooldownTimer?.cancel();
    _pureRotationHintTimer?.cancel();
    _pureRotationHintTimer = null;
    _coViewSyncWaitTimer?.cancel();
    _coViewSyncWaitTimer = null;
    _motionGovernor.cancel();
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
            if (!coupleStore.isPaired || coupleStore.isOutboundSyncBlocked) {
              return;
            }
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
    _precacheSettleTimer?.cancel();
    _precacheSettleTimer = null;
    _precacheEpoch++;
    _precacheQueue.clear();
    _activePrecacheCount = 0;
    _cancelPendingAspectStreams();
    _cancelPendingPrecacheStreams();
    _resolvedAspects.clear();
    _gestureKeys.clear();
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
    _resetCueSession();
    _reaction.dispose();
    _sharedVoicePlaying.dispose();
    _selectedCoViewBubbleNotifier.dispose();
    _isPullingDownNotifier.dispose();
    _isDraggingFlipUpNotifier.dispose();
    _isDraggingFlipDownNotifier.dispose();
    if (_backTiltSensorAttached) {
      _backTiltSensorAttached = false;
      TiltSensorService.instance.detach();
    }
    final ownedAssetPaths = <String>{
      for (final entry in widget.entries) entry.photo.assetPath,
      if (_liveEntriesCache != null)
        for (final entry in _liveEntriesCache!) entry.photo.assetPath,
    };
    PhotoImageProviders.releaseHighResViewerCache(
      assetPaths: ownedAssetPaths,
      configuration: _cachedImageConfig,
    );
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

  @override
  Widget build(BuildContext context) {
    if (!_mediaLeaseConfirmed) return const SizedBox.expand();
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
            _clearPendingFlip();
            _cancelHeartWindow();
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
              _syncBackTiltSensorSubscription();
            });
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
          final Widget viewerCardLayer = _buildViewerCardLayer(
            reduceMotion: reduceMotion,
            isWideSpread: isWideSpread,
            frontPhotoLayer: frontPhotoLayer,
            currentEntry: currentEntry,
            currentPhoto: currentPhoto,
            theme: theme,
            coupleStore: coupleStore,
            isPhotoSharedWithPartner: isPhotoSharedWithPartner,
            isTabletPortraitCard: isTabletPortraitCard,
            showSpreadSidePane: showSpreadSidePane,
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

          final Widget mainStageStack = _buildViewerMainStageStack(
            context,
            screenSize: screenSize,
            theme: theme,
            coupleStore: coupleStore,
            isCouplePaired: isCouplePaired,
            isWideSpread: isWideSpread,
            showSpreadSidePane: showSpreadSidePane,
            reduceMotion: reduceMotion,
            baseOverlayVisible: baseOverlayVisible,
            indexText: indexText,
            canCoViewCurrent: canCoViewCurrent,
            isCompactPhoneLandscape: isCompactPhoneLandscape,
            showCoViewOverlay: showCoViewOverlay,
            viewerCardLayer: viewerCardLayer,
            currentEntry: currentEntry,
            currentPhoto: currentPhoto,
            entries: entries,
            safeIdx: safeIdx,
          );

          return _buildViewerRootShell(
            theme: theme,
            screenSize: screenSize,
            safeIdx: safeIdx,
            entries: entries,
            mainStageStack: mainStageStack,
            isWideSpread: isWideSpread,
            showSpreadSidePane: showSpreadSidePane,
            reduceMotion: reduceMotion,
            spreadRightWidth: spreadRightWidth,
            mountSpreadSideContent: mountSpreadSideContent,
            currentEntry: currentEntry,
            currentPhoto: currentPhoto,
            coupleStore: coupleStore,
            isPhotoSharedWithPartner: isPhotoSharedWithPartner,
            isTabletPortraitCard: isTabletPortraitCard,
          );
        },
      ),
      ),
    );
  }

  late final ValueNotifier<
    ({bool isPaired, bool hasUnboundNotice, String? coViewSessionId})
  >
  _coupleModeNotifier;
  final List<({int epoch, ImageProvider provider})> _precacheQueue =
      <({int epoch, ImageProvider provider})>[];
  final List<({ImageStream stream, ImageStreamListener listener})>
  _pendingAspectStreams =
      <({ImageStream stream, ImageStreamListener listener})>[];
  final List<({ImageStream stream, ImageStreamListener listener})>
  _pendingPrecacheStreams =
      <({ImageStream stream, ImageStreamListener listener})>[];

  void _applyState(VoidCallback fn) => setState(fn);
}
