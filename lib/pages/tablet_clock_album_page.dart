import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/couple_space_model.dart';
import '../models/trash_item_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/sound_service.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/sync/couple_space_store.dart';
import '../services/wakelock_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import 'clock_album/clock_album_models.dart';
import 'clock_album/clock_backdrop_stage.dart';
import 'clock_album/clock_delivery.dart';
import 'clock_album/clock_control_dock.dart';
import 'clock_album/clock_face_avoidance.dart';
import 'clock_album/faces/cinematic_glass_clock_face.dart';
import 'clock_album/faces/dot_matrix_clock_face.dart';
import 'clock_album/faces/frosted_flip_clock_face.dart';
import 'clock_album/faces/liquid_whisper_clock_face.dart';
import 'clock_album/faces/stacked_editorial_clock_face.dart';
import 'clock_album/system_second_clock_controller.dart';
import 'viewer/viewer_display_controller.dart';

part 'clock_album/clock_photo_selection_part.dart';

/// V11.8 平板全屏「桌面电子时钟相册」主页面。
///
/// 统一承载 5 款高定大数字电子表盘与高清照片慢淡轮播：
/// - 整秒/整分自适应零漂移校时（关闭秒数降频 60× 省电、后台及被遮挡路由零唤醒）；
/// - 双人共管硬隐私隔离（`hiddenByMemberIds`、未揭晓惊喜盲盒相册、暗室路径、回收站、待删路径与未落盘 `sync://` 占位图）；
/// - AI 人脸焦点智能避让（结合视口与照片宽高比精确反解）+ 控台展开上区避让 + 整分 OLED 防烧屏漂移 + 夜间护眼柔暗；
/// - 零冲突手势与三段分层返回闭环（来源浮层 → 控制坞 → 退出时钟页）；
/// - 退出、路由被压栈与切后台自动清理防息屏、海浪声（带会话令牌校验）、定时器与系统沉浸栏。
class TabletClockAlbumPage extends StatefulWidget {
  const TabletClockAlbumPage({
    super.key,
    required this.libraryStore,
    required this.interactionStore,
    required this.theme,
    this.coupleSpaceStore,
    this.coupleLibraryBridge,
    this.clock,
    this.clockController,
    this.initialPhotoId,
    this.openDockOnEnter = false,
  });

  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final AdaptivePhotoTheme theme;

  /// 可选双人空间仓库，用于隐私硬隔离与单人/双人配对态文案适配。
  final CoupleSpaceStore? coupleSpaceStore;

  /// 可选双人图库桥接，用于读取当前成员隐藏照与惊喜盲盒空间隔离层。
  final CoupleLibraryBridge? coupleLibraryBridge;

  /// 可选时钟注入（供单测构造固定或可控时间；当 [clockController] 未传入时生效）。
  final DateTime Function()? clock;

  /// 可选校时控制器注入（供单测精确控制整秒边界与跨午夜触发）。
  final SystemSecondClockController? clockController;

  /// 可选首屏定位照片 ID（例如从看图页轻菜单「以此图开启桌面时钟」直达当前照片；仍严格经过隐私白名单过滤）。
  final String? initialPhotoId;

  /// 进入时钟页后是否自动升起底部控台（3.5 秒无操作照常自动隐退，方便针对当前照片即时调整表盘与设置）。
  final bool openDockOnEnter;

  @override
  State<TabletClockAlbumPage> createState() => _TabletClockAlbumPageState();
}

class _TabletClockAlbumPageState extends State<TabletClockAlbumPage>
    with WidgetsBindingObserver {
  static const Duration _dockAutoHideDuration = Duration(milliseconds: 3500);
  static const Duration _faceToastDuration = Duration(milliseconds: 1400);
  static const double _swipeDistanceThreshold = 56.0;
  static const double _swipeVelocityThreshold = 360.0;
  static const double _edgeSwipeGuardPx = 36.0;
  static const int _maxResolvedAspectRatioEntries = 64;

  /// 全局沉浸系统栏会话令牌：防止快速退出后 260ms 转场期内重新进入时钟页时，
  /// 旧页 `dispose()` 将新页的 `immersiveSticky` 冲刷回 `edgeToEdge`。
  static int _immersiveSessionSeq = 0;
  static int? _activeImmersiveSessionToken;

  final BackdropKey _faceBackdropKey = BackdropKey();
  final LinkedHashMap<String, double> _resolvedImageAspectRatios =
      LinkedHashMap<String, double>();

  late final SystemSecondClockController _clockController;
  late final bool _ownsClockController;

  late ClockFaceStyle _faceStyle;
  late bool _showSeconds;
  late bool _avoidFaceEnabled;
  late ClockSlideInterval _slideInterval;
  String? _albumFilterId;

  bool _dockVisible = false;
  bool _sourcePickerOpen = false;
  bool _dockInteractionHeld = false;
  bool _ambientSoundEnabled = false;
  bool _ambientPausedByLifecycle = false;
  bool _isInBackground = false;
  bool _isRouteActive = true;
  bool _exiting = false;
  bool _writingClockPref = false;

  late final int _wakelockToken;
  late final int _immersiveToken;
  int? _ambientSessionToken;

  late int _lastLibraryRevision;

  Timer? _slideshowTimer;
  Timer? _deliveryTimer;
  String? _seenDeliveryId;
  int _lastDeliveryAt = -1;
  String? _displayedDeliveryId;
  String? _deliveryText;
  LibraryPhotoEntry? _deliveryPhoto;
  int _backdropRevision = 0;
  Timer? _dockAutoHideTimer;
  Timer? _faceToastTimer;
  String? _faceToastText;

  List<LibraryPhotoEntry> _entries = const <LibraryPhotoEntry>[];
  ClockPhotoSource _effectiveSource = ClockPhotoSource.all;
  int _currentPhotoIndex = 0;
  String? _currentPhotoId;

  Alignment? _lastClockAlignment;
  double _lastScreenWidth = 1280.0;
  EdgeInsets _lastSystemGestureInsets = EdgeInsets.zero;
  bool _dragIgnoredEdge = false;
  double _dragAccumulatedDx = 0.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _loadPreferencesFromStore();

    _ownsClockController = widget.clockController == null;
    _clockController =
        widget.clockController ??
        SystemSecondClockController(
          clock: widget.clock,
          autoStart: false,
          perSecond: _showSeconds,
        );
    _clockController.setPerSecond(_showSeconds);

    _lastLibraryRevision = widget.libraryStore.libraryRevision;
    _rebuildPhotoEntries(
      preserveCurrent: false,
      preferredPhotoId: widget.initialPhotoId,
    );

    final initialDelivery = resolveClockDelivery(
      widget.coupleSpaceStore, _resolveEligibleEntries(),
    )?.delivery;
    _seenDeliveryId = initialDelivery?.entryId;
    _lastDeliveryAt = initialDelivery?.createdAtMs ?? -1;

    if (widget.openDockOnEnter) {
      _dockVisible = true;
      _scheduleDockAutoHide();
    }

    widget.libraryStore.addListener(_handleLibraryChanged);
    widget.interactionStore.addListener(_handleInteractionChanged);
    widget.coupleSpaceStore?.addListener(_handleCoupleSpaceChanged);
    PhotoImageProviders.syncBlobRevision.addListener(
      _handleSyncBlobRevisionChanged,
    );
    SoundService.instance.audioFocusLostNotifier.addListener(
      _handleAudioFocusLost,
    );

    _immersiveToken = ++_immersiveSessionSeq;
    _activeImmersiveSessionToken = _immersiveToken;
    _enterImmersiveMode();

    _wakelockToken = WakelockService.acquireSession();
    unawaited(WakelockService.enable(sessionToken: _wakelockToken));

    _clockController.start();
    _resetSlideshowTimer();
    _syncDisplayRefreshRate();
  }

  void _syncDisplayRefreshRate() {
    final bool shouldLowPower =
        mounted &&
        !_exiting &&
        _isRouteActive &&
        !_isInBackground &&
        !_dockVisible &&
        !_showSeconds &&
        !_sourcePickerOpen &&
        !_dockInteractionHeld;
    unawaited(
      ViewerDisplayController.setDisplayRefreshMode(
        lowPowerAmbient: shouldLowPower,
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool tickerEnabled = TickerMode.valuesOf(context).enabled;
    final bool routeCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    final bool nextActive = tickerEnabled && routeCurrent;
    if (nextActive == _isRouteActive) return;

    _isRouteActive = nextActive;
    if (!nextActive) {
      _suspendPlaybackAndWake(allowSetState: false, releaseSystemUi: !_exiting);
    } else {
      final AppLifecycleState? lifecycle =
          WidgetsBinding.instance.lifecycleState;
      if (lifecycle == null || lifecycle == AppLifecycleState.resumed) {
        _isInBackground = false;
      }
      if (!_isInBackground && !_exiting) {
        _resumePlaybackAndWake(wasSuspended: true, allowSetState: false);
      }
    }
  }

  @override
  void didUpdateWidget(covariant TabletClockAlbumPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    bool shouldRebuildPool = false;

    if (oldWidget.libraryStore != widget.libraryStore) {
      oldWidget.libraryStore.removeListener(_handleLibraryChanged);
      widget.libraryStore.addListener(_handleLibraryChanged);
      _lastLibraryRevision = widget.libraryStore.libraryRevision;
      _loadPreferencesFromStore();
      _clockController.setPerSecond(_showSeconds);
      shouldRebuildPool = true;
    }
    if (oldWidget.interactionStore != widget.interactionStore) {
      oldWidget.interactionStore.removeListener(_handleInteractionChanged);
      widget.interactionStore.addListener(_handleInteractionChanged);
      shouldRebuildPool = true;
    }
    if (oldWidget.coupleSpaceStore != widget.coupleSpaceStore) {
      oldWidget.coupleSpaceStore?.removeListener(_handleCoupleSpaceChanged);
      widget.coupleSpaceStore?.addListener(_handleCoupleSpaceChanged);
      shouldRebuildPool = true;
    }
    if (oldWidget.coupleLibraryBridge != widget.coupleLibraryBridge) {
      shouldRebuildPool = true;
    }

    if (shouldRebuildPool) {
      _rebuildPhotoEntries(preserveCurrent: true);
      if (oldWidget.coupleSpaceStore != widget.coupleSpaceStore) {
        _clearDelivery(revoked: true, notify: false);
        final initial = resolveClockDelivery(widget.coupleSpaceStore, _resolveEligibleEntries())?.delivery;
        _seenDeliveryId = initial?.entryId;
        _lastDeliveryAt = initial?.createdAtMs ?? -1;
      } else {
        _refreshDelivery();
      }
      _resetSlideshowTimer();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.libraryStore.removeListener(_handleLibraryChanged);
    widget.interactionStore.removeListener(_handleInteractionChanged);
    widget.coupleSpaceStore?.removeListener(_handleCoupleSpaceChanged);
    PhotoImageProviders.syncBlobRevision.removeListener(
      _handleSyncBlobRevisionChanged,
    );
    SoundService.instance.audioFocusLostNotifier.removeListener(
      _handleAudioFocusLost,
    );

    _deliveryTimer?.cancel();
    _cancelSlideshowTimer();
    _cancelDockAutoHideTimer();
    _cancelFaceToastTimer();

    if (_ownsClockController) {
      _clockController.dispose();
    } else {
      _clockController.pause();
    }

    unawaited(WakelockService.disable(sessionToken: _wakelockToken));
    final int? ambientToken = _ambientSessionToken;
    _ambientSessionToken = null;
    if (ambientToken != null) {
      unawaited(SoundService.instance.stopAmbient(sessionToken: ambientToken));
    }

    _restoreSystemUi();
    unawaited(
      ViewerDisplayController.setDisplayRefreshMode(lowPowerAmbient: false),
    );
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (!mounted || _exiting || !_isRouteActive) return;
      final bool wasInBackground = _isInBackground;
      _isInBackground = false;
      _resumePlaybackAndWake(
        wasSuspended: wasInBackground,
        allowSetState: true,
      );
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      // Flutter 3.x 退后台可能依次派发 hidden -> paused，守卫确保只执行一次。
      if (_isInBackground) return;
      _isInBackground = true;
      _suspendPlaybackAndWake(allowSetState: true);
    }
  }

  void _suspendPlaybackAndWake({
    bool allowSetState = true,
    bool releaseSystemUi = false,
  }) {
    _clearDelivery(revoked: true, notify: allowSetState);
    _seenDeliveryId = resolveClockDelivery(
      widget.coupleSpaceStore,
      _resolveEligibleEntries(),
    )?.delivery.entryId;
    _clockController.pause();
    _cancelSlideshowTimer();
    _cancelDockAutoHideTimer();
    _cancelFaceToastTimer();
    _dockInteractionHeld = false;
    if (_faceToastText != null) {
      if (allowSetState && mounted) {
        setState(() => _faceToastText = null);
      } else {
        _faceToastText = null;
      }
    }
    unawaited(WakelockService.disable(sessionToken: _wakelockToken));
    _syncDisplayRefreshRate();
    if (releaseSystemUi && _activeImmersiveSessionToken == _immersiveToken) {
      try {
        unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      } catch (_) {
        // 测试或不支持系统栏恢复的宿主静默忽略。
      }
    }
    if (_ambientSoundEnabled && !_ambientPausedByLifecycle) {
      final int? token = _ambientSessionToken;
      if (token != null &&
          SoundService.instance.isAmbientSessionActive(token)) {
        _ambientPausedByLifecycle = true;
        unawaited(SoundService.instance.pauseAmbient());
      }
    }
  }

  void _resumePlaybackAndWake({
    required bool wasSuspended,
    required bool allowSetState,
  }) {
    if (!mounted || _exiting || !_isRouteActive || _isInBackground) return;
    _enterImmersiveMode();
    _clockController.syncNow();
    unawaited(WakelockService.enable(sessionToken: _wakelockToken));
    _resetSlideshowTimer();
    if (_dockVisible && !_sourcePickerOpen && !_dockInteractionHeld) {
      _scheduleDockAutoHide();
    }
    _syncDisplayRefreshRate();
    if (wasSuspended && _ambientSoundEnabled && _ambientPausedByLifecycle) {
      _ambientPausedByLifecycle = false;
      final int? token = _ambientSessionToken;
      if (token != null &&
          SoundService.instance.isAmbientSessionActive(token)) {
        unawaited(SoundService.instance.resumeAmbient());
      } else {
        _ambientSessionToken = null;
        if (allowSetState && mounted) {
          setState(() => _ambientSoundEnabled = false);
        } else {
          _ambientSoundEnabled = false;
        }
      }
    }
  }

  void _handleAudioFocusLost() {
    if (!mounted) return;
    if (!SoundService.instance.audioFocusLostNotifier.value) return;
    SoundService.instance.acknowledgeAudioFocusLost();
    if (!_ambientSoundEnabled) return;
    final int? ambientToken = _ambientSessionToken;
    _ambientSessionToken = null;
    _ambientPausedByLifecycle = false;
    setState(() => _ambientSoundEnabled = false);
    if (ambientToken != null) {
      unawaited(SoundService.instance.stopAmbient(sessionToken: ambientToken));
    }
  }

  void _writeClockPreference(VoidCallback action) {
    _writingClockPref = true;
    try {
      action();
    } finally {
      _writingClockPref = false;
    }
  }

  void _loadPreferencesFromStore() {
    _faceStyle = ClockFaceStyle.fromStorage(
      widget.libraryStore.clockFaceStyleId,
    );
    _showSeconds = widget.libraryStore.clockShowSeconds;
    _avoidFaceEnabled = widget.libraryStore.clockAvoidFaceEnabled;
    _slideInterval = ClockSlideInterval.fromSeconds(
      widget.libraryStore.clockSlideIntervalSeconds,
    );
    _albumFilterId = widget.libraryStore.clockAlbumFilterId;
  }

  void _handleLibraryChanged() {
    if (!mounted || _writingClockPref) return;
    final int nextLibRev = widget.libraryStore.libraryRevision;
    final bool photoDataChanged = nextLibRev != _lastLibraryRevision;
    final String? prevFilterId = _albumFilterId;
    final ClockSlideInterval prevInterval = _slideInterval;
    final bool prevShowSeconds = _showSeconds;

    _lastLibraryRevision = nextLibRev;
    final ClockFaceStyle nextStyle = ClockFaceStyle.fromStorage(
      widget.libraryStore.clockFaceStyleId,
    );
    final bool nextShowSeconds = widget.libraryStore.clockShowSeconds;
    final bool nextAvoidFace = widget.libraryStore.clockAvoidFaceEnabled;
    final ClockSlideInterval nextInterval = ClockSlideInterval.fromSeconds(
      widget.libraryStore.clockSlideIntervalSeconds,
    );
    final String? nextFilterId = widget.libraryStore.clockAlbumFilterId;

    final bool filterChanged = nextFilterId != prevFilterId;
    final bool intervalChanged = nextInterval != prevInterval;

    setState(() {
      _faceStyle = nextStyle;
      _showSeconds = nextShowSeconds;
      _avoidFaceEnabled = nextAvoidFace;
      _slideInterval = nextInterval;
      _albumFilterId = nextFilterId;
      if (photoDataChanged || filterChanged) {
        _rebuildPhotoEntries(preserveCurrent: !filterChanged);
      }
    });

    if (nextShowSeconds != prevShowSeconds) {
      _clockController.setPerSecond(nextShowSeconds);
      _syncDisplayRefreshRate();
    }

    _refreshDelivery();
    if (photoDataChanged || filterChanged || intervalChanged) {
      _resetSlideshowTimer();
    }
  }

  void _handleInteractionChanged() {
    if (!mounted) return;
    final bool watchingFavorites =
        _albumFilterId?.trim() == ClockPhotoSource.favoritesFilterId;
    final int prevCount = _entries.length;
    setState(() {
      if (watchingFavorites) {
        _rebuildPhotoEntries(preserveCurrent: true);
      }
    });
    if (watchingFavorites && _entries.length != prevCount) {
      _resetSlideshowTimer();
    }
  }

  void _handleCoupleSpaceChanged() {
    if (!mounted) return;
    final int prevCount = _entries.length;
    final String? prevPhotoId = _currentPhotoId;
    setState(() {
      _rebuildPhotoEntries(preserveCurrent: true);
    });
    _refreshDelivery();
    if (_entries.length != prevCount || _currentPhotoId != prevPhotoId) {
      _resetSlideshowTimer();
    }
  }

  void _handleSyncBlobRevisionChanged() {
    if (!mounted) return;
    final int prevCount = _entries.length;
    final String? prevPhotoId = _currentPhotoId;
    final List<String> prevIds = _entries
        .map((LibraryPhotoEntry e) => e.photo.id)
        .toList(growable: false);
    _rebuildPhotoEntries(preserveCurrent: true);
    _refreshDelivery();
    bool changed = _entries.length != prevIds.length;
    if (!changed) {
      for (int i = 0; i < _entries.length; i++) {
        if (_entries[i].photo.id != prevIds[i]) {
          changed = true;
          break;
        }
      }
    }
    if (!changed && _currentPhotoId == prevPhotoId) return;
    setState(() {});
    if (_entries.length != prevCount || _currentPhotoId != prevPhotoId) {
      _resetSlideshowTimer();
    }
  }

  void _clearDelivery({bool revoked = false, bool notify = true}) {
    _deliveryTimer?.cancel();
    _deliveryTimer = null;
    if (_deliveryPhoto == null) return;
    void clear() {
      _deliveryPhoto = null;
      _deliveryText = null;
      _displayedDeliveryId = null;
      if (revoked) _backdropRevision++;
    }

    if (notify && mounted) {
      setState(clear);
    } else {
      clear();
    }
  }

  void _refreshDelivery() {
    final eligible = _resolveEligibleEntries();
    final store = widget.coupleSpaceStore;
    final result = resolveClockDelivery(store, eligible);
    final active = _deliveryPhoto;
    if (_displayedDeliveryId != null && active != null) {
      final partner = store?.space.partner;
      final stillShared = store != null && store.isPaired && partner != null &&
          store.mergeEngine.widgetDeliveries(fromMemberId: partner.memberId,
              viewerMemberId: store.myMemberId).any((e) => e.entryId == _displayedDeliveryId);
      final stillEligible = eligible.any((e) => e.photo.id == active.photo.id &&
          e.photo.assetPath == active.photo.assetPath);
      if (!stillShared || !stillEligible) {
        _clearDelivery(revoked: true);
        _resetSlideshowTimer();
      }
    }
    if (result == null ||
        _isInBackground ||
        !_isRouteActive ||
        _exiting ||
        result.delivery.entryId == _seenDeliveryId ||
        result.delivery.createdAtMs < _lastDeliveryAt ||
        (result.delivery.createdAtMs == _lastDeliveryAt &&
            result.delivery.entryId.compareTo(_seenDeliveryId ?? '') <= 0)) {
      return;
    }
    _seenDeliveryId = result.delivery.entryId;
    _lastDeliveryAt = result.delivery.createdAtMs;
    _cancelSlideshowTimer();
    setState(() {
      _displayedDeliveryId = result.delivery.entryId;
      _deliveryPhoto = result.photo;
      _deliveryText = result.delivery.text;
    });
    _deliveryTimer?.cancel();
    _deliveryTimer = Timer(const Duration(seconds: 12), () {
      if (!mounted) return;
      _clearDelivery();
      _resetSlideshowTimer();
    });
  }

  void _handleImageAspectRatioResolved(String photoId, double aspectRatio) {
    if (!mounted) return;
    if (!aspectRatio.isFinite || aspectRatio <= 0.1 || aspectRatio >= 10.0) {
      return;
    }
    final double? previous = _resolvedImageAspectRatios[photoId];
    if (previous != null && (previous - aspectRatio).abs() <= 0.01) {
      return;
    }
    _resolvedImageAspectRatios.remove(photoId);
    _resolvedImageAspectRatios[photoId] = aspectRatio;
    while (_resolvedImageAspectRatios.length > _maxResolvedAspectRatioEntries) {
      _resolvedImageAspectRatios.remove(_resolvedImageAspectRatios.keys.first);
    }
    if (photoId == _currentPhotoId) {
      if (SchedulerBinding.instance.schedulerPhase ==
          SchedulerPhase.persistentCallbacks) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _currentPhotoId == photoId) {
            setState(() {});
          }
        });
      } else {
        setState(() {});
      }
    }
  }

  double? _resolveImageAspectRatio(PhotoItem? photo) {
    if (photo == null) return null;
    final double? resolved = _resolvedImageAspectRatios[photo.id];
    if (resolved != null &&
        resolved.isFinite &&
        resolved > 0.1 &&
        resolved < 10.0) {
      return resolved;
    }
    final String hint = photo.aspectHint.trim().toLowerCase();
    final double? parsed = double.tryParse(hint);
    if (parsed != null && parsed.isFinite && parsed > 0.1 && parsed < 10.0) {
      return parsed;
    }
    if (hint == 'square') return 1.0;
    if (hint == 'portrait') return 0.75;
    if (hint == 'landscape') return 1.6;
    return photo.isLandscape ? 1.6 : 0.75;
  }

  void _enterImmersiveMode() {
    if (_activeImmersiveSessionToken != _immersiveToken) return;
    try {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
      );
    } catch (_) {
      // 测试或不支持沉浸模式的宿主静默忽略。
    }
  }

  void _restoreSystemUi() {
    if (_activeImmersiveSessionToken != _immersiveToken) return;
    _activeImmersiveSessionToken = null;
    try {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      unawaited(SystemChrome.restoreSystemUIOverlays());
    } catch (_) {
      // 测试或不支持系统栏恢复的宿主静默忽略。
    }
  }

  void _cancelSlideshowTimer() {
    _slideshowTimer?.cancel();
    _slideshowTimer = null;
  }

  void _resetSlideshowTimer() {
    _cancelSlideshowTimer();
    if (_isInBackground ||
        !_isRouteActive ||
        _exiting ||
        _displayedDeliveryId != null ||
        _slideInterval.isPaused ||
        _entries.length <= 1) {
      return;
    }
    final Duration? interval = _slideInterval.duration;
    if (interval == null) return;
    _slideshowTimer = Timer(interval, () {
      if (!mounted || _isInBackground || !_isRouteActive || _exiting) return;
      _stepPhoto(1, fromTimer: true);
    });
  }

  void _cancelDockAutoHideTimer() {
    _dockAutoHideTimer?.cancel();
    _dockAutoHideTimer = null;
  }

  void _scheduleDockAutoHide() {
    _cancelDockAutoHideTimer();
    if (!_dockVisible ||
        _sourcePickerOpen ||
        _dockInteractionHeld ||
        _isInBackground ||
        !_isRouteActive ||
        _exiting) {
      return;
    }
    _dockAutoHideTimer = Timer(_dockAutoHideDuration, () {
      if (!mounted || _sourcePickerOpen || _dockInteractionHeld) return;
      setState(() => _dockVisible = false);
      _syncDisplayRefreshRate();
    });
  }

  void _cancelFaceToastTimer() {
    _faceToastTimer?.cancel();
    _faceToastTimer = null;
  }

  void _showFaceToast(ClockFaceStyle style) {
    _cancelFaceToastTimer();
    setState(() {
      _faceToastText = '${style.counterLabel} · ${style.displayName}';
    });
    _faceToastTimer = Timer(_faceToastDuration, () {
      if (!mounted) return;
      setState(() => _faceToastText = null);
    });
  }

  void _toggleDockVisibility() {
    if (_dockVisible) {
      _cancelDockAutoHideTimer();
      setState(() {
        _dockVisible = false;
        _sourcePickerOpen = false;
        _dockInteractionHeld = false;
      });
    } else {
      setState(() => _dockVisible = true);
      _scheduleDockAutoHide();
    }
    _syncDisplayRefreshRate();
  }

  void _closeSourcePicker() {
    if (!_sourcePickerOpen) return;
    setState(() => _sourcePickerOpen = false);
    if (_dockVisible) {
      _scheduleDockAutoHide();
    }
    _syncDisplayRefreshRate();
  }

  void _handleSourcePickerOpenChanged(bool open) {
    if (_sourcePickerOpen != open && mounted) {
      setState(() => _sourcePickerOpen = open);
    } else {
      _sourcePickerOpen = open;
    }
    if (open) {
      _cancelDockAutoHideTimer();
    } else if (_dockVisible) {
      _scheduleDockAutoHide();
    }
    _syncDisplayRefreshRate();
  }

  void _handleDockInteractionHoldChanged(bool holding) {
    if (_dockInteractionHeld == holding) return;
    _dockInteractionHeld = holding;
    if (holding) {
      _cancelDockAutoHideTimer();
    } else if (_dockVisible && !_sourcePickerOpen) {
      _scheduleDockAutoHide();
    }
    _syncDisplayRefreshRate();
  }

  void _selectFaceStyle(ClockFaceStyle nextStyle, {required bool showToast}) {
    if (_faceStyle == nextStyle) return;
    setState(() => _faceStyle = nextStyle);
    _writeClockPreference(
      () => widget.libraryStore.setClockFaceStyleId(nextStyle.storageValue),
    );
    if (showToast) {
      unawaited(V3HapticsBridge.trigger('light_tap'));
      _showFaceToast(nextStyle);
    }
  }

  void _selectPhotoSource(ClockPhotoSource source) {
    _albumFilterId = source.filterId;
    _writeClockPreference(
      () => widget.libraryStore.setClockAlbumFilterId(source.filterId),
    );
    setState(() {
      _currentPhotoIndex = 0;
      _currentPhotoId = null;
      _rebuildPhotoEntries(preserveCurrent: false);
    });
    _resetSlideshowTimer();
  }

  void _cycleSlideInterval() {
    final ClockSlideInterval next = _slideInterval.next;
    setState(() => _slideInterval = next);
    _writeClockPreference(
      () => widget.libraryStore.setClockSlideIntervalSeconds(next.seconds),
    );
    _resetSlideshowTimer();
  }

  void _toggleShowSeconds() {
    final bool next = !_showSeconds;
    setState(() => _showSeconds = next);
    _clockController.setPerSecond(next);
    _syncDisplayRefreshRate();
    _writeClockPreference(() => widget.libraryStore.setClockShowSeconds(next));
  }

  void _toggleAvoidFace() {
    final bool next = !_avoidFaceEnabled;
    setState(() => _avoidFaceEnabled = next);
    _writeClockPreference(
      () => widget.libraryStore.setClockAvoidFaceEnabled(next),
    );
  }

  void _toggleAmbientSound() {
    final bool next = !_ambientSoundEnabled;
    setState(() => _ambientSoundEnabled = next);
    if (next) {
      _ambientPausedByLifecycle = false;
      _ambientSessionToken ??= SoundService.instance.acquireAmbientSession();
      unawaited(
        SoundService.instance.startAmbient(sessionToken: _ambientSessionToken),
      );
    } else {
      _ambientPausedByLifecycle = false;
      final int? token = _ambientSessionToken;
      _ambientSessionToken = null;
      if (token != null) {
        unawaited(SoundService.instance.stopAmbient(sessionToken: token));
      }
    }
  }

  void _stepPhoto(int delta, {bool fromTimer = false}) {
    if (!fromTimer && _deliveryPhoto != null) _clearDelivery();
    if (_entries.length <= 1) {
      _cancelSlideshowTimer();
      return;
    }
    final int nextIndex =
        (_currentPhotoIndex + delta + _entries.length) % _entries.length;
    setState(() {
      _currentPhotoIndex = nextIndex;
      _currentPhotoId = _entries[nextIndex].photo.id;
    });
    if (!fromTimer) {
      unawaited(V3HapticsBridge.trigger('light_tap'));
    }
    _resetSlideshowTimer();
  }

  bool _isInEdgeSwipeGuard(double globalDx) {
    final double leftGuard = math.max(
      _edgeSwipeGuardPx,
      _lastSystemGestureInsets.left,
    );
    final double rightGuard = math.max(
      _edgeSwipeGuardPx,
      _lastSystemGestureInsets.right,
    );
    return globalDx < leftGuard || globalDx > _lastScreenWidth - rightGuard;
  }

  void _handleHorizontalDragDown(DragDownDetails details) {
    _dragIgnoredEdge = _isInEdgeSwipeGuard(details.globalPosition.dx);
    _dragAccumulatedDx = 0.0;
  }

  void _handleHorizontalDragStart(DragStartDetails details) {
    if (!_dragIgnoredEdge && _isInEdgeSwipeGuard(details.globalPosition.dx)) {
      _dragIgnoredEdge = true;
    }
    _dragAccumulatedDx = 0.0;
  }

  void _handleHorizontalDragUpdate(DragUpdateDetails details) {
    if (_dragIgnoredEdge) return;
    _dragAccumulatedDx += details.delta.dx;
  }

  void _handleHorizontalDragEnd(DragEndDetails details) {
    if (_dragIgnoredEdge) {
      _dragIgnoredEdge = false;
      _dragAccumulatedDx = 0.0;
      return;
    }
    final double vx = details.primaryVelocity ?? 0.0;
    final double dx = _dragAccumulatedDx;
    _dragAccumulatedDx = 0.0;

    bool switched = false;
    if (dx <= -_swipeDistanceThreshold || vx <= -_swipeVelocityThreshold) {
      _selectFaceStyle(_faceStyle.next, showToast: true);
      switched = true;
    } else if (dx >= _swipeDistanceThreshold || vx >= _swipeVelocityThreshold) {
      _selectFaceStyle(_faceStyle.previous, showToast: true);
      switched = true;
    }
    if (switched && _dockVisible) {
      _scheduleDockAutoHide();
    }
  }

  void _handleHorizontalDragCancel() {
    _dragIgnoredEdge = false;
    _dragAccumulatedDx = 0.0;
  }

  Future<void> _exitClockAlbum() async {
    if (_exiting || !mounted) return;
    final NavigatorState navigator = Navigator.of(context);
    if (!navigator.canPop()) return;
    _exiting = true;
    _cancelDockAutoHideTimer();
    _cancelSlideshowTimer();
    _clockController.pause();
    if (_dockVisible || _sourcePickerOpen) {
      setState(() {
        _dockVisible = false;
        _sourcePickerOpen = false;
        _dockInteractionHeld = false;
      });
    }
    navigator.pop();
  }

  Widget _buildClockFace({
    required ClockFaceStyle style,
    required ClockPhotoDisplayContext displayContext,
  }) {
    return switch (style) {
      ClockFaceStyle.frostedFlip => FrostedFlipClockFace(
        controller: _clockController,
        displayContext: displayContext,
      ),
      ClockFaceStyle.cinematicGlass => CinematicGlassClockFace(
        controller: _clockController,
        displayContext: displayContext,
      ),
      ClockFaceStyle.stackedEditorial => StackedEditorialClockFace(
        controller: _clockController,
        displayContext: displayContext,
      ),
      ClockFaceStyle.dotMatrix => DotMatrixClockFace(
        controller: _clockController,
        displayContext: displayContext,
      ),
      ClockFaceStyle.liquidWhisper => LiquidWhisperClockFace(
        controller: _clockController,
        displayContext: displayContext,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Size screenSize = MediaQuery.sizeOf(context);
    final EdgeInsets systemGestureInsets = MediaQuery.systemGestureInsetsOf(
      context,
    );
    _lastScreenWidth = screenSize.width;
    _lastSystemGestureInsets = systemGestureInsets;

    final double edgeTapWidth = screenSize.width * 0.10;
    // 仅在多图纯享态启用左右 10% 边缘双击切图；单图或控台展开态彻底关闭以实现 0ms 单击响应。
    final bool enableEdgeDoubleTap = _entries.length > 1 && !_dockVisible;

    final ClockThemePalette palette = ClockThemePalette.fromTheme(widget.theme);
    final bool isCouplePaired = widget.coupleSpaceStore?.isPaired ?? false;

    final LibraryPhotoEntry? currentEntry =
        _deliveryPhoto ??
        (_entries.isEmpty ? null : _entries[_currentPhotoIndex]);
    final LibraryPhotoEntry? nextEntry = _entries.length > 1
        ? _entries[(_currentPhotoIndex + 1) % _entries.length]
        : null;
    final PhotoItem? currentPhoto = currentEntry?.photo;

    final double viewportAspectRatio = screenSize.height > 0
        ? screenSize.width / screenSize.height
        : 1.6;
    final bool trackAvoidanceHysteresis =
        _avoidFaceEnabled && _faceStyle != ClockFaceStyle.liquidWhisper;
    final ClockAvoidancePlan avoidancePlan = ClockFaceAvoidance.resolve(
      faceStyle: _faceStyle,
      avoidFaceEnabled: _avoidFaceEnabled,
      photo: currentPhoto,
      viewportAspectRatio: viewportAspectRatio,
      imageAspectRatio: _resolveImageAspectRatio(currentPhoto),
      previousClockAlignment: trackAvoidanceHysteresis
          ? _lastClockAlignment
          : null,
    );
    _lastClockAlignment = trackAvoidanceHysteresis
        ? avoidancePlan.clockAlignment
        : null;

    final Alignment effectiveClockAlignment = _dockVisible
        ? Alignment(
            avoidancePlan.clockAlignment.x,
            math.min(avoidancePlan.clockAlignment.y, -0.22),
          )
        : avoidancePlan.clockAlignment;
    final ClockAvoidancePlan stageAvoidancePlan =
        effectiveClockAlignment == avoidancePlan.clockAlignment
        ? avoidancePlan
        : ClockAvoidancePlan(
            clockAlignment: effectiveClockAlignment,
            photoAlignment: avoidancePlan.photoAlignment,
            topScrimAlpha: avoidancePlan.topScrimAlpha,
            bottomScrimAlpha: avoidancePlan.bottomScrimAlpha,
            isFaceAvoided: avoidancePlan.isFaceAvoided,
          );
    final bool framelessClockScrim =
        _faceStyle == ClockFaceStyle.cinematicGlass ||
        _faceStyle == ClockFaceStyle.stackedEditorial ||
        _faceStyle == ClockFaceStyle.dotMatrix;

    final List<WhisperNote> whispers = currentPhoto == null
        ? const <WhisperNote>[]
        : widget.interactionStore.whispersFor(currentPhoto);
    final List<ClockPhotoSourceOption> sourceOptions = _buildSourceOptions();
    final bool suppressEmptyHint = _dockVisible || _faceToastText != null;
    final bool isCompactHeight = screenSize.height < 480.0;
    final double toastTopPadding = _dockVisible
        ? (isCompactHeight ? 64.0 : 74.0)
        : (isCompactHeight ? 14.0 : 22.0);

    return PopScope(
      canPop: !_dockVisible && !_sourcePickerOpen,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (didPop) {
          _exiting = true;
          _cancelDockAutoHideTimer();
          _cancelSlideshowTimer();
          _clockController.pause();
          return;
        }
        if (_sourcePickerOpen) {
          _closeSourcePicker();
        } else if (_dockVisible) {
          _toggleDockVisibility();
        }
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: palette.backdropBottom,
          body: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              // 照片背景舞台 + 5 款高定数字表盘层（按跨日与护眼窗口精准联动刷新）
              ValueListenableBuilder<ClockDateSnapshot>(
                valueListenable: _clockController.dateSnapshotNotifier,
                builder:
                    (
                      BuildContext context,
                      ClockDateSnapshot dateSnapshot,
                      Widget? _,
                    ) {
                      final int? togetherDays = widget.libraryStore
                          .togetherDaysOn(dateSnapshot.anchorDate);
                      final ResolvedAnniversary? nearestAnniversary = widget
                          .libraryStore
                          .resolveNearestAnniversaryOn(dateSnapshot.anchorDate);
                      final ClockPhotoDisplayContext displayContext =
                          ClockPhotoDisplayContext(
                            photo: currentPhoto,
                            albumTitle: currentEntry?.album.title ?? '',
                            whispers: whispers,
                            showAnniversarySubtitle:
                                widget.libraryStore.clockAnniversaryEnabled,
                            togetherDays: togetherDays,
                            nearestAnniversary: nearestAnniversary,
                            locationCaption: currentPhoto?.location ?? '',
                            showSeconds: _showSeconds,
                            nightCareActive: dateSnapshot.isNightCareWindow,
                            reduceMotion: reduceMotion,
                            isCouplePaired: isCouplePaired,
                            palette: palette,
                          );

                      return Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          ClockBackdropStage(
                            key: ValueKey(_backdropRevision),
                            photo: currentPhoto,
                            nextPhoto: nextEntry?.photo,
                            avoidancePlan: stageAvoidancePlan,
                            nightCareActive: dateSnapshot.isNightCareWindow,
                            reduceMotion: reduceMotion,
                            emptyHintText:
                                ClockBackdropStage.defaultEmptyHintText,
                            suppressEmptyHint: suppressEmptyHint,
                            palette: palette,
                            framelessClockScrim: framelessClockScrim,
                            onImageAspectRatioResolved:
                                _handleImageAspectRatioResolved,
                            emptyHintBurnInMinuteNotifier:
                                _clockController.hourMinuteNotifier,
                          ),
                          BackdropGroup(
                            backdropKey: _faceBackdropKey,
                            child: IgnorePointer(
                              child: SafeArea(
                                child: ClockBurnInShiftWrapper(
                                  minuteNotifier:
                                      _clockController.minuteNotifier,
                                  hourNotifier: _clockController.hourNotifier,
                                  reduceMotion: reduceMotion,
                                  child: AnimatedAlign(
                                    key: const Key('clock_face_animated_align'),
                                    alignment: effectiveClockAlignment,
                                    duration: reduceMotion
                                        ? const Duration(milliseconds: 160)
                                        : const Duration(milliseconds: 650),
                                    curve: Curves.easeInOutCubic,
                                    child: AnimatedSwitcher(
                                      duration: reduceMotion
                                          ? const Duration(milliseconds: 140)
                                          : const Duration(milliseconds: 300),
                                      switchInCurve: Curves.easeOutCubic,
                                      switchOutCurve: Curves.easeInCubic,
                                      child: KeyedSubtree(
                                        key: ValueKey<ClockFaceStyle>(
                                          _faceStyle,
                                        ),
                                        child: _buildClockFace(
                                          style: _faceStyle,
                                          displayContext: displayContext,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
              ),

              if (_deliveryText != null && _deliveryText!.trim().isNotEmpty)
                Positioned(
                  left: 22, bottom: 24,
                  child: IgnorePointer(child: SafeArea(child: TweenAnimationBuilder<double>(
                    key: ValueKey(('clock_stamp_animation', _displayedDeliveryId)),
                    tween: Tween(begin: 0, end: 1),
                    duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 900),
                    builder: (context, opacity, child) => Opacity(opacity: opacity, child: child),
                    child: ConstrainedBox(
                      key: const Key('clock_delivery_stamp'),
                      constraints: BoxConstraints(maxWidth: screenSize.width * .6),
                      child: DecoratedBox(
                        decoration: BoxDecoration(color: palette.glassFillBottom,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: palette.glassBorder)),
                        child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          child: Text(_deliveryText!, maxLines: 2, overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.editorialCaptionStyle(color: palette.textPrimary, fontSize: 13)),
                        ),
                      ),
                    ),
                  ))),
                ),

              // 全屏中央轻触切控台 + 左右轻滑切表盘（对称守卫左右系统手势边缘）
              Positioned.fill(
                child: Semantics(
                  container: true,
                  label: '桌面时钟画布，轻点显示或隐藏控制栏',
                  child: GestureDetector(
                    key: const Key('clock_canvas_gesture_layer'),
                    behavior: HitTestBehavior.translucent,
                    onTap: _toggleDockVisibility,
                    onHorizontalDragDown: _handleHorizontalDragDown,
                    onHorizontalDragStart: _handleHorizontalDragStart,
                    onHorizontalDragUpdate: _handleHorizontalDragUpdate,
                    onHorizontalDragEnd: _handleHorizontalDragEnd,
                    onHorizontalDragCancel: _handleHorizontalDragCancel,
                    child: const SizedBox.expand(),
                  ),
                ),
              ),

              // 左侧 10% 边缘区：多图纯享态双击切上一张照片
              if (enableEdgeDoubleTap)
                Positioned(
                  top: 0,
                  bottom: 0,
                  left: 0,
                  width: edgeTapWidth,
                  child: GestureDetector(
                    key: const Key('clock_left_edge_double_tap'),
                    behavior: HitTestBehavior.translucent,
                    onDoubleTap: () => _stepPhoto(-1),
                    child: const SizedBox.expand(),
                  ),
                ),

              // 右侧 10% 边缘区：多图纯享态双击切下一张照片
              if (enableEdgeDoubleTap)
                Positioned(
                  top: 0,
                  bottom: 0,
                  right: 0,
                  width: edgeTapWidth,
                  child: GestureDetector(
                    key: const Key('clock_right_edge_double_tap'),
                    behavior: HitTestBehavior.translucent,
                    onDoubleTap: () => _stepPhoto(1),
                    child: const SizedBox.expand(),
                  ),
                ),

              // 顶部 1.4s 滑切表盘极简胶囊提示（如 `2/5 · 电影通透`）
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: EdgeInsets.only(top: toastTopPadding),
                      child: Center(
                        child: MediaQuery.withClampedTextScaling(
                          maxScaleFactor: 1.15,
                          child: AnimatedSwitcher(
                            duration: reduceMotion
                                ? const Duration(milliseconds: 100)
                                : const Duration(milliseconds: 220),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            child: _faceToastText == null
                                ? const SizedBox.shrink(
                                    key: ValueKey<String>(
                                      'clock_face_toast_empty',
                                    ),
                                  )
                                : DecoratedBox(
                                    key: const Key('clock_face_toast'),
                                    decoration: BoxDecoration(
                                      color: palette.glassFillBottom,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: palette.glassBorder,
                                        width: 0.8,
                                      ),
                                      boxShadow: const <BoxShadow>[
                                        BoxShadow(
                                          color: Color(0x44000000),
                                          blurRadius: 16,
                                          offset: Offset(0, 6),
                                        ),
                                      ],
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 16,
                                        vertical: 8,
                                      ),
                                      child: Text(
                                        _faceToastText!,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style:
                                            ThemeTypography.editorialCaptionStyle(
                                              color: palette.textPrimary,
                                              fontSize: 13.0,
                                              letterSpacing: 0.3,
                                              fontWeight: FontWeight.w500,
                                            ),
                                      ),
                                    ),
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              // 轻触唤出、3.5s 自动隐退的极简中文控台
              ClockControlDock(
                visible: _dockVisible,
                anniversaryEnabled: widget.libraryStore.clockAnniversaryEnabled,
                chargingAutoEnabled:
                    widget.libraryStore.clockChargingAutoEnabled,
                onToggleAnniversary: () =>
                    widget.libraryStore.setClockAnniversaryEnabled(
                      !widget.libraryStore.clockAnniversaryEnabled,
                    ),
                onToggleChargingAuto: () =>
                    widget.libraryStore.setClockChargingAutoEnabled(
                      !widget.libraryStore.clockChargingAutoEnabled,
                    ),
                activeStyle: _faceStyle,
                currentSource: _effectiveSource,
                sourceOptions: sourceOptions,
                slideInterval: _slideInterval,
                showSeconds: _showSeconds,
                avoidFaceEnabled: _avoidFaceEnabled,
                ambientSoundEnabled: _ambientSoundEnabled,
                canSwitchPhoto: _entries.length > 1,
                reduceMotion: reduceMotion,
                onExitTap: _exitClockAlbum,
                onSelectStyle: (ClockFaceStyle style) =>
                    _selectFaceStyle(style, showToast: false),
                onSelectPhotoSource: _selectPhotoSource,
                onCycleSlideInterval: _cycleSlideInterval,
                onToggleShowSeconds: _toggleShowSeconds,
                onToggleAvoidFace: _toggleAvoidFace,
                onToggleAmbientSound: _toggleAmbientSound,
                onPrevPhotoTap: () => _stepPhoto(-1),
                onNextPhotoTap: () => _stepPhoto(1),
                onUserInteraction: _scheduleDockAutoHide,
                sourcePickerOpen: _sourcePickerOpen,
                onSourcePickerOpenChanged: _handleSourcePickerOpenChanged,
                onUserInteractionHoldChanged: _handleDockInteractionHoldChanged,
                palette: palette,
                isCouplePaired: isCouplePaired,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
