import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/media_import_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/motion_player_service.dart';
import '../services/photo_warmup_service.dart';
import '../services/sound_service.dart';
import '../services/tilt_sensor_service.dart';
import '../services/wakelock_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/glass_toast.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/photo_zoom_route.dart';
import '../widgets/silk_shader_canvas.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/theater_bgm_sheet.dart';
import 'viewer/viewer_display_controller.dart';

/// 沉浸暗房高对比暖金（与暗底对比度 >= 9.2:1，高于 WCAG AAA 7:1）。
const Color _kTheaterWarmGold = Color(0xFFD9B684);

/// 精装画框诗签柔和暗影（静态常量，不影响字形缓存）。
const List<Shadow> _kEditorialTextShadows = <Shadow>[
  Shadow(
    color: Color(0x8A000000),
    blurRadius: 6,
    offset: Offset(0, 1),
  ),
];

/// V10.0 双人剧场电影级人脸感知 Ken Burns 运镜模式。
enum KenBurnsCameraMode {
  classicCenterPush,
  faceZoomIn,
  coupleGentlePan,
}

/// 电影级 Ken Burns 运镜轨迹规划快照（纯数学模型，支持单元测试直接验证边界与防出画）。
@immutable
class TheaterKenBurnsPlan {
  const TheaterKenBurnsPlan({
    required this.mode,
    required this.alignment,
    required this.startScale,
    required this.endScale,
    required this.startOffset,
    required this.endOffset,
    required this.focusX,
    required this.focusY,
    required this.hasFaceFocus,
  });

  final KenBurnsCameraMode mode;
  final Alignment alignment;
  final double startScale;
  final double endScale;
  final Offset startOffset;
  final Offset endOffset;
  final double focusX;
  final double focusY;
  final bool hasFaceFocus;

  /// 按当前照片的 AI 人脸焦点与视口尺寸动态规划运镜轨迹，确保绝不把人脸推出画外。
  factory TheaterKenBurnsPlan.forPhoto(
    PhotoItem photo, {
    required int index,
    required Size viewportSize,
  }) {
    final double w = viewportSize.width.isFinite && viewportSize.width > 0
        ? viewportSize.width
        : 390.0;
    final double h = viewportSize.height.isFinite && viewportSize.height > 0
        ? viewportSize.height
        : 844.0;

    if (!photo.hasFaceFocus) {
      final double dir = index.isEven ? 1.0 : -1.0;
      return TheaterKenBurnsPlan(
        mode: KenBurnsCameraMode.classicCenterPush,
        alignment: Alignment.center,
        startScale: 1.02,
        endScale: 1.075,
        startOffset: Offset.zero,
        endOffset: Offset(dir * 6.0, -4.0),
        focusX: 0.0,
        focusY: 0.0,
        hasFaceFocus: false,
      );
    }

    final double fx = photo.focusX!.clamp(-1.0, 1.0).toDouble();
    final double fy = photo.focusY!.clamp(-1.0, 1.0).toDouble();
    final bool preferPan =
        (photo.isCouplePhoto && index.isOdd) ||
        (!photo.isCouplePhoto && index % 3 == 2);

    if (preferPan) {
      const double startScale = 1.08;
      const double endScale = 1.14;
      final double maxSafeStartDx = (startScale - 1.0) * 0.5 * w * 0.85;
      final double maxSafeEndDx = (endScale - 1.0) * 0.5 * w * 0.85;
      final double maxSafeDy = (startScale - 1.0) * 0.5 * h * 0.85;
      final double targetCenterDx = (-fx * w * 0.16).clamp(
        -maxSafeEndDx,
        maxSafeEndDx,
      );
      final double targetCenterDy = (-fy * h * 0.14).clamp(
        -maxSafeDy,
        maxSafeDy,
      );
      final double panSpan = math.min(maxSafeStartDx * 0.55, 16.0);
      final double dir = index.isEven ? 1.0 : -1.0;
      final Offset startOff = Offset(
        (targetCenterDx - dir * panSpan).clamp(-maxSafeStartDx, maxSafeStartDx),
        targetCenterDy,
      );
      final Offset endOff = Offset(
        (targetCenterDx + dir * panSpan).clamp(-maxSafeEndDx, maxSafeEndDx),
        targetCenterDy,
      );
      return TheaterKenBurnsPlan(
        mode: KenBurnsCameraMode.coupleGentlePan,
        alignment: Alignment(fx * 0.65, fy * 0.65),
        startScale: startScale,
        endScale: endScale,
        startOffset: startOff,
        endOffset: endOff,
        focusX: fx,
        focusY: fy,
        hasFaceFocus: true,
      );
    }

    const double startScale = 1.03;
    const double endScale = 1.15;
    final double maxStartDx = (startScale - 1.0) * 0.5 * w * 0.80;
    final double maxStartDy = (startScale - 1.0) * 0.5 * h * 0.80;
    final double maxEndDx = (endScale - 1.0) * 0.5 * w * 0.85;
    final double maxEndDy = (endScale - 1.0) * 0.5 * h * 0.85;

    final Offset startOff = Offset(
      (-fx * w * 0.03).clamp(-maxStartDx, maxStartDx),
      (-fy * h * 0.03).clamp(-maxStartDy, maxStartDy),
    );
    final Offset endOff = Offset(
      (-fx * w * 0.18).clamp(-maxEndDx, maxEndDx),
      (-fy * h * 0.16).clamp(-maxEndDy, maxEndDy),
    );
    return TheaterKenBurnsPlan(
      mode: KenBurnsCameraMode.faceZoomIn,
      alignment: Alignment(fx * 0.72, fy * 0.72),
      startScale: startScale,
      endScale: endScale,
      startOffset: startOff,
      endOffset: endOff,
      focusX: fx,
      focusY: fy,
      hasFaceFocus: true,
    );
  }

  /// 计算进度 `t ∈ [0, 1]` 时的缩放与位移参数（采用电影级平滑缓动）。
  ({double scale, Offset offset}) evaluate(double t) {
    final double clamped = t.isFinite ? t.clamp(0.0, 1.0) : 0.0;
    final double eased = Curves.easeInOutSine.transform(clamped);
    final double scale = startScale + (endScale - startScale) * eased;
    final Offset offset = Offset.lerp(startOffset, endOffset, eased)!;
    return (scale: scale, offset: offset);
  }

  /// 计算归一化人脸质心在进度 `t` 变换后落于视口归一化坐标 `[-1, 1]` 的位置（用于防出画断言）。
  Offset projectedFaceNormalizedAt(double t, Size viewportSize) {
    final double w = viewportSize.width > 0 ? viewportSize.width : 390.0;
    final double h = viewportSize.height > 0 ? viewportSize.height : 844.0;
    final frame = evaluate(t);
    final double xPx = focusX * (w * 0.5) * frame.scale + frame.offset.dx;
    final double yPx = focusY * (h * 0.5) * frame.scale + frame.offset.dy;
    return Offset(xPx / (w * 0.5), yPx / (h * 0.5));
  }
}

enum _PlaybackStage { intro, playing, ending }

enum MemoryStylePreset {
  warmFilm('暖光胶片'),
  liquidDream('液态梦境'),
  polaroid('复古拍立得');

  const MemoryStylePreset(this.label);
  final String label;
}

class _TheaterMotionState {
  const _TheaterMotionState({
    this.textureId,
    this.photoId,
    this.photoIndex,
    this.videoAspectRatio,
    this.isPlaying = false,
    this.hasFirstFrame = false,
    this.mountTexture = false,
  });

  static const idle = _TheaterMotionState();

  final int? textureId;
  final String? photoId;
  final int? photoIndex;
  final double? videoAspectRatio;
  final bool isPlaying;
  final bool hasFirstFrame;
  final bool mountTexture;

  _TheaterMotionState copyWith({
    int? textureId,
    bool clearTexture = false,
    String? photoId,
    bool clearPhotoId = false,
    int? photoIndex,
    bool clearPhotoIndex = false,
    double? videoAspectRatio,
    bool clearAspectRatio = false,
    bool? isPlaying,
    bool? hasFirstFrame,
    bool? mountTexture,
  }) {
    return _TheaterMotionState(
      textureId: clearTexture ? null : (textureId ?? this.textureId),
      photoId: clearPhotoId ? null : (photoId ?? this.photoId),
      photoIndex: clearPhotoIndex ? null : (photoIndex ?? this.photoIndex),
      videoAspectRatio: clearAspectRatio
          ? null
          : (videoAspectRatio ?? this.videoAspectRatio),
      isPlaying: isPlaying ?? this.isPlaying,
      hasFirstFrame: hasFirstFrame ?? this.hasFirstFrame,
      mountTexture: mountTexture ?? this.mountTexture,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _TheaterMotionState &&
          other.textureId == textureId &&
          other.photoId == photoId &&
          other.photoIndex == photoIndex &&
          other.videoAspectRatio == videoAspectRatio &&
          other.isPlaying == isPlaying &&
          other.hasFirstFrame == hasFirstFrame &&
          other.mountTexture == mountTexture;

  @override
  int get hashCode => Object.hash(
    textureId,
    photoId,
    photoIndex,
    videoAspectRatio,
    isPlaying,
    hasFirstFrame,
    mountTexture,
  );
}

/// 放映模式 · V6.1 120Hz 高级双模式电影剧场：
/// - 逐帧时钟与切镜进度由局部 `ValueNotifier` 驱动，常规帧零整页 `setState()`；
/// - 宽银幕电影（柔暖胶片曝光呼入 + 稳定匀速慢推 + 2.35:1 遮幅黑边 + 逐字柔焦显影字幕）；
/// - 复古拍立得桌面剧场（弧线飞入落桌堆叠 + 仅顶层聚焦卡播放动态 + 底层历史卡静帧 + 3×3 拼墙收尾）；
/// - 全模式支持实况照片强制静音连播、动图循环与后台/音频焦点一致性恢复。
class MemoryPlayerPage extends StatefulWidget {
  const MemoryPlayerPage({
    super.key,
    required this.album,
    required this.store,
    this.libraryStore,
    this.originOffset,
  });

  final AlbumModel album;
  final MemoryInteractionStore store;
  final AlbumLibraryStore? libraryStore;
  final Offset? originOffset;

  @override
  State<MemoryPlayerPage> createState() => _MemoryPlayerPageState();
}

class _MemoryPlayerPageState extends State<MemoryPlayerPage>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const int _introDurationMs = 1500;
  static const int _photoDurationMs = 4000;
  static const int _crossFadeMs = 520;

  late final Ticker _ticker;
  late final AnimationController _revealController;
  final ValueNotifier<int> _stageElapsedMs = ValueNotifier<int>(0);
  final ValueNotifier<int> _fadeElapsedMs = ValueNotifier<int>(_crossFadeMs);
  final ValueNotifier<_TheaterMotionState> _motionState =
      ValueNotifier<_TheaterMotionState>(_TheaterMotionState.idle);

  StreamSubscription<MotionPlayerEvent>? _motionEventSub;
  Timer? _motionFadeDisposeTimer;
  Timer? _hudHideTimer;
  Duration? _lastTickElapsed;

  _PlaybackStage _stage = _PlaybackStage.intro;
  MemoryStylePreset _stylePreset = MemoryStylePreset.warmFilm;
  int _currentIndex = 0;
  int? _outgoingIndex;
  int _replayEpoch = 0;
  int _warmupEpoch = 0;
  int _motionSessionGen = 0;
  int _lastHandledBgmFallbackTick = 0;
  String? _playedLiveSlotKey;

  bool _userPaused = false;
  bool _holdPaused = false;
  bool _backgroundPaused = false;
  bool _hudVisible = true;
  bool _pendingBgmSwitch = false;
  bool _bgmSheetOpen = false;
  bool _sessionAcquired = false;
  bool _wakelockHeld = false;
  ViewerOrientationLockMode _orientationLock =
      ViewerOrientationLockMode.unlocked;

  bool get _isPaused => _userPaused || _holdPaused || _backgroundPaused;

  AlbumModel? get _persistedAlbum =>
      widget.libraryStore?.albumById(widget.album.albumId);

  bool get _canManageBgm => _persistedAlbum != null;

  String? get _effectiveBgmPath {
    final persisted = _persistedAlbum;
    if (persisted != null) {
      return persisted.hasCustomBgm ? persisted.bgmPath!.trim() : null;
    }
    return widget.album.hasCustomBgm ? widget.album.bgmPath!.trim() : null;
  }

  String get _effectiveBgmTitle {
    final source = _persistedAlbum ?? widget.album;
    if (source.hasCustomBgm) {
      final title = source.bgmTitle?.trim();
      return (title != null && title.isNotEmpty) ? title : '自定义配乐';
    }
    return '默认 · 海浪轻语';
  }

  int? _ambientSessionToken;
  int? _wakelockToken;
  int? _motionOwnerToken;
  bool _wasMutedBeforeTheater = false;
  late final Animation<double> _fadeOutOpacity = _ListenableOpacityAnimation(
    _fadeElapsedMs,
    (fadeMs) => 1.0 - Curves.easeInOut.transform((fadeMs / _crossFadeMs).clamp(0.0, 1.0)),
  );
  late final Animation<double> _fadeInOpacity = _ListenableOpacityAnimation(
    _fadeElapsedMs,
    (fadeMs) => Curves.easeInOut.transform((fadeMs / _crossFadeMs).clamp(0.0, 1.0)),
  );

  void _syncMainTicker() {
    final bool shouldRun =
        _sessionAcquired &&
        widget.album.photos.isNotEmpty &&
        !_isPaused &&
        _stage != _PlaybackStage.ending &&
        !_backgroundPaused;
    if (shouldRun) {
      if (!_ticker.isActive) {
        _lastTickElapsed = null;
        _ticker.start();
      }
    } else {
      if (_ticker.isActive) {
        _ticker.stop();
      }
      _lastTickElapsed = null;
    }
  }

  void _syncWakelock({required bool active}) {
    if (!_sessionAcquired || _wakelockToken == null) return;
    if (active) {
      if (!_wakelockHeld) {
        _wakelockHeld = true;
        unawaited(WakelockService.enable(sessionToken: _wakelockToken));
      }
    } else {
      if (_wakelockHeld) {
        _wakelockHeld = false;
        unawaited(WakelockService.disable(sessionToken: _wakelockToken));
      }
    }
  }

  @override
  void initState() {
    super.initState();
    final bool isEmptyAlbum = widget.album.photos.isEmpty;
    _sessionAcquired = !isEmptyAlbum;
    _wasMutedBeforeTheater = SoundService.instance.isMuted.value;
    WidgetsBinding.instance.addObserver(this);
    _orientationLock = ViewerDisplayController.orientationLockMode;
    _enterImmersiveMode();

    _revealController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
    _ticker = createTicker(_onTick);

    if (_sessionAcquired) {
      _ambientSessionToken = SoundService.instance.acquireAmbientSession();
      _wakelockToken = WakelockService.acquireSession();
      _motionOwnerToken = MotionPlayerService.instance.acquireOwnerToken();
      SoundService.instance.audioFocusLostNotifier.addListener(
        _onAudioFocusLostChanged,
      );
      _lastHandledBgmFallbackTick =
          SoundService.instance.customBgmFallbackTickNotifier.value;
      SoundService.instance.customBgmFallbackTickNotifier.addListener(
        _onCustomBgmFallback,
      );
      _motionEventSub = MotionPlayerService.instance.events.listen(
        _onMotionPlayerEvent,
        onError: (_) {},
      );
      TiltSensorService.instance.attach();
      _wakelockHeld = true;
      unawaited(WakelockService.enable(sessionToken: _wakelockToken));
      unawaited(ViewerDisplayController.acquireHdrColorMode());
      unawaited(ViewerDisplayController.acquireLandscapeSupport());
      unawaited(
        SoundService.instance.startAmbient(
          customAudioPath: _effectiveBgmPath,
          sessionToken: _ambientSessionToken,
        ),
      );
      _syncMainTicker();

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        if (AppMotion.reduceMotionOf(context)) {
          _revealController.value = 1.0;
        } else {
          _revealController.forward();
        }
        _warmupPhotos();
      });
    } else {
      _revealController.value = 1.0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduceMotionOf(context)) {
      _stopLivePhotoPlayback();
    }
  }

  @override
  void dispose() {
    _hudHideTimer?.cancel();
    _motionFadeDisposeTimer?.cancel();
    _motionSessionGen += 1;
    unawaited(_motionEventSub?.cancel());
    _motionEventSub = null;
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _revealController.dispose();
    _stageElapsedMs.dispose();
    _fadeElapsedMs.dispose();
    _motionState.dispose();
    GlassToast.dismiss();
    if (_sessionAcquired) {
      SoundService.instance.audioFocusLostNotifier.removeListener(
        _onAudioFocusLostChanged,
      );
      SoundService.instance.customBgmFallbackTickNotifier.removeListener(
        _onCustomBgmFallback,
      );
      final isAmbientOwner =
          _ambientSessionToken != null &&
          SoundService.instance.isAmbientSessionActive(_ambientSessionToken!);
      unawaited(
        MotionPlayerService.instance.disposeTexture(
          _motionState.value.textureId,
          _motionOwnerToken,
        ),
      );
      TiltSensorService.instance.detach();
      if (isAmbientOwner &&
          !_wasMutedBeforeTheater &&
          SoundService.instance.isMuted.value) {
        unawaited(SoundService.instance.setMuted(false));
      }
      unawaited(
        SoundService.instance.stopAmbient(sessionToken: _ambientSessionToken),
      );
      if (_wakelockHeld) {
        _wakelockHeld = false;
        unawaited(WakelockService.disable(sessionToken: _wakelockToken));
      }
      unawaited(ViewerDisplayController.releaseLandscapeSupport());
      unawaited(ViewerDisplayController.releaseHdrColorMode());
    }
    _restoreSystemUi();
    super.dispose();
  }

  Future<void> _toggleOrientationLock() async {
    final orientation = MediaQuery.orientationOf(context);
    final next = await ViewerDisplayController.toggleOrientationLock(
      currentOrientation: orientation,
    );
    if (!mounted) return;
    setState(() => _orientationLock = next);
    _wakeHud();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_sessionAcquired) {
      return;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(SoundService.instance.pauseAmbient());
      _syncWakelock(active: false);
      _stopLivePhotoPlayback(pauseBeforeDispose: true);
      if (_stage != _PlaybackStage.ending &&
          (!_backgroundPaused || !_userPaused || _holdPaused)) {
        _hudHideTimer?.cancel();
        setState(() {
          _backgroundPaused = true;
          _userPaused = true;
          _holdPaused = false;
          _hudVisible = true;
          _lastTickElapsed = null;
        });
      }
      _syncMainTicker();
    } else if (state == AppLifecycleState.resumed) {
      // 回到前台时若由后台暂停，保持暂停态并展示舞台中央「轻触继续」胶囊，等待用户轻触恢复
      if (_backgroundPaused && _stage != _PlaybackStage.ending) {
        _lastTickElapsed = null;
      } else if (!_isPaused && _stage != _PlaybackStage.ending) {
        _syncWakelock(active: true);
      }
      _syncMainTicker();
    }
  }

  void _onAudioFocusLostChanged() {
    if (!mounted) return;
    if (!SoundService.instance.audioFocusLostNotifier.value) return;
    SoundService.instance.acknowledgeAudioFocusLost();
    final bool wasAudible = !SoundService.instance.isMuted.value;
    if (wasAudible) {
      unawaited(SoundService.instance.setMuted(true));
    }
    _wakeHud();
    if (wasAudible) {
      final photos = widget.album.photos;
      final theme = photos.isNotEmpty
          ? AdaptivePhotoTheme.fromPhoto(
              photos[_currentIndex.clamp(0, photos.length - 1)],
              atmosphere: ThemeAtmosphere.velvetDark,
            )
          : AdaptivePhotoTheme.fallbackDark;
      GlassToast.show(
        context,
        '声音已被其他应用占用，已切换为静音',
        theme: theme,
        icon: Icons.music_off_rounded,
      );
    }
  }

  void _onCustomBgmFallback() {
    if (!mounted) return;
    final int tick = SoundService.instance.customBgmFallbackTickNotifier.value;
    if (tick == _lastHandledBgmFallbackTick) return;
    _lastHandledBgmFallbackTick = tick;
    final photos = widget.album.photos;
    final theme = photos.isNotEmpty
        ? AdaptivePhotoTheme.fromPhoto(
            photos[_currentIndex.clamp(0, photos.length - 1)],
            atmosphere: ThemeAtmosphere.velvetDark,
          )
        : AdaptivePhotoTheme.fallbackDark;
    GlassToast.show(
      context,
      '自定义配乐不可用，已切换为海浪氛围音',
      theme: theme,
      icon: Icons.music_off_rounded,
    );
  }

  Future<void> _openBgmSheet(AdaptivePhotoTheme theme) async {
    final store = widget.libraryStore;
    if (_bgmSheetOpen || store == null || !_canManageBgm) return;
    _bgmSheetOpen = true;
    final bool wasPlayingBeforeSheet =
        !_isPaused && _stage != _PlaybackStage.ending;
    bool bgmChangedInSheet = false;
    V3HapticsBridge.trigger('light_tap');
    _hudHideTimer?.cancel();

    final cinemaSheetTheme = AdaptivePhotoTheme.fromGalleryTheme(
      themeId: GalleryThemeId.eveningCinema,
    );

    try {
      await showTheaterBgmSheet(
        context: context,
        theme: cinemaSheetTheme,
        libraryStore: store,
        albumId: widget.album.albumId,
        fallbackAlbum: widget.album,
        sheetKey: const Key('theater_bgm_sheet'),
        pickButtonKey: const Key('theater_bgm_pick_btn'),
        resetButtonKey: const Key('theater_bgm_reset_btn'),
        showResetWhenDefault: false,
        onPickAudio: () async {
          final bool wasManualPausedBeforePick =
              _userPaused && !_backgroundPaused;
          final res = await MediaImportService.instance.pickAudio();
          final String? newPath = res.path?.trim();
          if (!mounted) {
            if (res.status == AudioPickStatus.success &&
                newPath != null &&
                newPath.isNotEmpty &&
                !store.containsMediaPath(newPath)) {
              unawaited(MediaImportService.instance.deleteLocalFile(newPath));
            }
            return false;
          }
          if (res.status == AudioPickStatus.cancelled) {
            return false;
          }
          if (res.status != AudioPickStatus.success ||
              newPath == null ||
              newPath.isEmpty) {
            GlassToast.show(
              context,
              DiagnosticLogService.describeStructuredError(res.errorCode),
              theme: theme,
              icon: Icons.music_off_rounded,
            );
            return false;
          }
          if (store.albumById(widget.album.albumId) == null) {
            if (!store.containsMediaPath(newPath)) {
              unawaited(MediaImportService.instance.deleteLocalFile(newPath));
            }
            return true;
          }
          final String newTitle =
              (res.title != null && res.title!.trim().isNotEmpty)
              ? res.title!.trim()
              : '自定义配乐';
          store.updateAlbum(
            albumId: widget.album.albumId,
            bgmPath: newPath,
            bgmTitle: newTitle,
          );
          bgmChangedInSheet = true;
          if (!wasManualPausedBeforePick &&
              _backgroundPaused &&
              _stage != _PlaybackStage.ending) {
            setState(() {
              _backgroundPaused = false;
              _userPaused = false;
              _holdPaused = false;
              _lastTickElapsed = null;
            });
            _syncWakelock(active: true);
            _syncMainTicker();
            _syncActiveMotionForCurrentPhoto(allowRestartSamePhoto: true);
          }
          if (!_isPaused && _stage != _PlaybackStage.ending) {
            _pendingBgmSwitch = false;
            unawaited(
              SoundService.instance.switchAmbient(customAudioPath: newPath),
            );
          } else {
            _pendingBgmSwitch = true;
          }
          V3HapticsBridge.trigger('glass_switch');
          if (mounted) {
            GlassToast.show(
              context,
              '已切换剧场配乐：$newTitle',
              theme: theme,
              icon: Icons.music_note_rounded,
            );
          }
          return true;
        },
        onResetToDefault: () async {
          if (store.albumById(widget.album.albumId) == null) {
            return true;
          }
          store.updateAlbum(
            albumId: widget.album.albumId,
            clearBgm: true,
          );
          bgmChangedInSheet = true;
          if (wasPlayingBeforeSheet &&
              _backgroundPaused &&
              _stage != _PlaybackStage.ending) {
            setState(() {
              _backgroundPaused = false;
              _userPaused = false;
              _holdPaused = false;
              _lastTickElapsed = null;
            });
            _syncWakelock(active: true);
            _syncMainTicker();
            _syncActiveMotionForCurrentPhoto(allowRestartSamePhoto: true);
          }
          if (!_isPaused && _stage != _PlaybackStage.ending) {
            _pendingBgmSwitch = false;
            unawaited(
              SoundService.instance.switchAmbient(customAudioPath: null),
            );
          } else {
            _pendingBgmSwitch = true;
          }
          V3HapticsBridge.trigger('light_tap');
          if (mounted) {
            GlassToast.show(
              context,
              '已恢复默认海浪氛围音',
              theme: theme,
              icon: Icons.waves_rounded,
            );
          }
          return true;
        },
      );
    } finally {
      _bgmSheetOpen = false;
    }

    if (mounted) {
      if (wasPlayingBeforeSheet &&
          !bgmChangedInSheet &&
          _isPaused &&
          _stage != _PlaybackStage.ending) {
        setState(() {
          _userPaused = false;
          _backgroundPaused = false;
          _holdPaused = false;
          _lastTickElapsed = null;
        });
        _syncWakelock(active: true);
        _syncMainTicker();
        if (!SoundService.instance.isMuted.value) {
          if (_pendingBgmSwitch) {
            _pendingBgmSwitch = false;
            unawaited(
              SoundService.instance.switchAmbient(
                customAudioPath: _effectiveBgmPath,
              ),
            );
          } else {
            unawaited(SoundService.instance.resumeAmbient());
          }
        }
        _syncActiveMotionForCurrentPhoto(allowRestartSamePhoto: true);
      }
      _scheduleHudAutoHide(delayMs: 2500);
    }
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

  void _warmupPhotos() {
    if (widget.album.photos.isEmpty) {
      return;
    }
    final epoch = ++_warmupEpoch;
    unawaited(
      PhotoWarmupService.warmupPolaroidTheater(
        context,
        widget.album,
        startingIndex: _currentIndex,
        tier: _stylePreset == MemoryStylePreset.polaroid
            ? PhotoDecodeTier.polaroidStage
            : PhotoDecodeTier.fullHero,
        stillForAnimated: true,
        isCurrent: () => mounted && epoch == _warmupEpoch,
      ),
    );
  }

  void _scheduleHudAutoHide({int delayMs = 2000}) {
    _hudHideTimer?.cancel();
    if (_stage != _PlaybackStage.playing || _isPaused) {
      return;
    }
    _hudHideTimer = Timer(Duration(milliseconds: delayMs), () {
      if (mounted && _stage == _PlaybackStage.playing && !_isPaused) {
        setState(() => _hudVisible = false);
      }
    });
  }

  void _wakeHud() {
    if (!_hudVisible) {
      setState(() => _hudVisible = true);
    }
    _scheduleHudAutoHide(delayMs: 3000);
  }

  PhotoItem? _currentPhotoOrNull() {
    final photos = widget.album.photos;
    if (photos.isEmpty) return null;
    return photos[_currentIndex.clamp(0, photos.length - 1)];
  }

  String _liveSlotKey(PhotoItem photo, int index) =>
      '${_replayEpoch}_${index}_${photo.id}';

  void _syncActiveMotionForCurrentPhoto({bool allowRestartSamePhoto = false}) {
    if (!mounted) return;
    if (_stage != _PlaybackStage.playing ||
        _isPaused ||
        AppMotion.reduceMotionOf(context)) {
      _stopLivePhotoPlayback();
      return;
    }
    final photo = _currentPhotoOrNull();
    if (photo == null || !photo.isLivePhoto || !photo.hasLocalMotionVideo) {
      _stopLivePhotoPlayback();
      return;
    }
    final slotKey = _liveSlotKey(photo, _currentIndex);
    if (!allowRestartSamePhoto && _playedLiveSlotKey == slotKey) {
      return;
    }
    unawaited(_startLivePhotoPlayback(photo, _currentIndex, slotKey));
  }

  Future<void> _startLivePhotoPlayback(
    PhotoItem photo,
    int photoIndex,
    String slotKey,
  ) async {
    if (!mounted ||
        _stage != _PlaybackStage.playing ||
        _isPaused ||
        AppMotion.reduceMotionOf(context) ||
        !photo.isLivePhoto ||
        !photo.hasLocalMotionVideo) {
      return;
    }

    _motionFadeDisposeTimer?.cancel();
    _motionFadeDisposeTimer = null;
    final int gen = ++_motionSessionGen;
    _playedLiveSlotKey = slotKey;

    _motionState.value = _TheaterMotionState(
      photoId: photo.id,
      photoIndex: photoIndex,
      isPlaying: true,
    );

    // 剧场实况连播强制静音，确保背景氛围音连贯不冲突
    final session = await MotionPlayerService.instance.prepare(
      photo.motionVideoPath!,
      muted: true,
      looping: false,
      ownerToken: _motionOwnerToken,
    );

    if (!mounted ||
        gen != _motionSessionGen ||
        _stage != _PlaybackStage.playing ||
        _isPaused ||
        _currentIndex != photoIndex ||
        _currentPhotoOrNull()?.id != photo.id ||
        AppMotion.reduceMotionOf(context)) {
      if (session != null) {
        unawaited(
          MotionPlayerService.instance.disposeTexture(session.textureId),
        );
      }
      if (mounted && gen == _motionSessionGen) {
        _motionState.value = _TheaterMotionState.idle;
      }
      return;
    }

    if (session == null) {
      _motionState.value = _TheaterMotionState.idle;
      return;
    }

    _motionState.value = _motionState.value.copyWith(
      textureId: session.textureId,
      photoId: photo.id,
      photoIndex: photoIndex,
      videoAspectRatio: session.aspectRatio,
      isPlaying: true,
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
      _motionState.value = _TheaterMotionState.idle;
    }
  }

  void _onMotionPlayerEvent(MotionPlayerEvent event) {
    if (!mounted) return;
    final current = _motionState.value;
    if (current.textureId == null || event.textureId != current.textureId) {
      return;
    }
    switch (event.type) {
      case MotionPlayerEventType.firstFrame:
        if (!current.isPlaying) return;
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
        final int completedTextureId = event.textureId;
        final int gen = _motionSessionGen;
        _motionState.value = current.copyWith(
          isPlaying: false,
          hasFirstFrame: false,
        );
        _motionFadeDisposeTimer?.cancel();
        _motionFadeDisposeTimer = Timer(const Duration(milliseconds: 160), () {
          _motionFadeDisposeTimer = null;
          if (!mounted || gen != _motionSessionGen) return;
          final latest = _motionState.value;
          if (latest.textureId == completedTextureId && !latest.isPlaying) {
            _motionState.value = _TheaterMotionState.idle;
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
    bool pauseBeforeDispose = false,
    bool clearSlotMark = false,
  }) {
    _motionFadeDisposeTimer?.cancel();
    _motionFadeDisposeTimer = null;
    _motionSessionGen += 1;
    if (clearSlotMark) {
      _playedLiveSlotKey = null;
    }
    final prev = _motionState.value;
    final int? prevTextureId = prev.textureId;
    if (prev != _TheaterMotionState.idle) {
      _motionState.value = _TheaterMotionState.idle;
    }
    if (prevTextureId != null) {
      if (pauseBeforeDispose) {
        unawaited(MotionPlayerService.instance.pause(prevTextureId));
      }
      unawaited(MotionPlayerService.instance.disposeTexture(prevTextureId));
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted) {
      return;
    }
    if (widget.album.photos.isEmpty ||
        _isPaused ||
        _stage == _PlaybackStage.ending ||
        _backgroundPaused) {
      _syncMainTicker();
      return;
    }

    final previous = _lastTickElapsed;
    _lastTickElapsed = elapsed;
    if (previous == null) {
      return;
    }

    final deltaMs = (elapsed - previous).inMilliseconds.clamp(0, 2000);
    if (deltaMs <= 0) {
      return;
    }

    final int nextStageMs = _stageElapsedMs.value + deltaMs;

    if (_stage == _PlaybackStage.intro) {
      if (nextStageMs >= _introDurationMs) {
        _stageElapsedMs.value = 0;
        _fadeElapsedMs.value = _crossFadeMs;
        setState(() {
          _stage = _PlaybackStage.playing;
          _currentIndex = 0;
          _outgoingIndex = null;
        });
        _playTransitionCue();
        _warmupPhotos();
        _scheduleHudAutoHide(delayMs: 2000);
        _syncActiveMotionForCurrentPhoto(allowRestartSamePhoto: true);
      } else {
        _stageElapsedMs.value = nextStageMs;
      }
      return;
    }

    if (_stage == _PlaybackStage.playing && nextStageMs >= _photoDurationMs) {
      _stopLivePhotoPlayback(clearSlotMark: true);
      if (_currentIndex + 1 < widget.album.photos.length) {
        final int nextIndex = _currentIndex + 1;
        _stageElapsedMs.value = 0;
        _fadeElapsedMs.value = 0;
        setState(() {
          _outgoingIndex = _currentIndex;
          _currentIndex = nextIndex;
        });
        _playTransitionCue();
        _warmupPhotos();
        _syncActiveMotionForCurrentPhoto(allowRestartSamePhoto: true);
      } else {
        _hudHideTimer?.cancel();
        _stageElapsedMs.value = 0;
        _fadeElapsedMs.value = _crossFadeMs;
        setState(() {
          _outgoingIndex = null;
          _stage = _PlaybackStage.ending;
          _hudVisible = true;
        });
        _syncMainTicker();
      }
      return;
    }

    if (_outgoingIndex != null) {
      final int nextFadeMs = _fadeElapsedMs.value + deltaMs;
      if (nextFadeMs >= _crossFadeMs) {
        _fadeElapsedMs.value = _crossFadeMs;
        _stageElapsedMs.value = nextStageMs;
        setState(() {
          _outgoingIndex = null;
        });
        return;
      }
      _fadeElapsedMs.value = nextFadeMs;
    }

    // 常规帧仅推进局部 ValueNotifier，零整页 setState()
    _stageElapsedMs.value = nextStageMs;
  }

  void _playTransitionCue() {
    if (_stylePreset == MemoryStylePreset.polaroid) {
      unawaited(SoundService.instance.playSfx(AppSoundEffect.shutter));
      V3HapticsBridge.trigger('polaroid_drop');
    }
  }

  void _resumeFromPause() {
    if (_stage == _PlaybackStage.ending) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _userPaused = false;
      _backgroundPaused = false;
      _holdPaused = false;
      _lastTickElapsed = null;
    });
    _syncWakelock(active: true);
    _syncMainTicker();
    _scheduleHudAutoHide(delayMs: 2200);
    if (!SoundService.instance.isMuted.value) {
      if (_pendingBgmSwitch) {
        _pendingBgmSwitch = false;
        unawaited(
          SoundService.instance.switchAmbient(
            customAudioPath: _effectiveBgmPath,
          ),
        );
      } else {
        unawaited(SoundService.instance.resumeAmbient());
      }
    }
    _syncActiveMotionForCurrentPhoto(allowRestartSamePhoto: true);
  }

  void _toggleUserPause() {
    if (_isPaused) {
      _resumeFromPause();
      return;
    }
    _stopLivePhotoPlayback(pauseBeforeDispose: true);
    _hudHideTimer?.cancel();
    setState(() {
      _userPaused = true;
      _backgroundPaused = false;
      _hudVisible = true;
      _lastTickElapsed = null;
    });
    _syncMainTicker();
    unawaited(SoundService.instance.pauseAmbient());
  }

  void _handleStageTap() {
    if (_backgroundPaused && _stage != _PlaybackStage.ending) {
      _resumeFromPause();
      return;
    }
    _wakeHud();
  }

  void _switchStyle(MemoryStylePreset preset) {
    if (_stylePreset == preset) {
      return;
    }
    V3HapticsBridge.trigger('glass_switch');
    unawaited(SoundService.instance.playSfx(AppSoundEffect.glassTap));
    setState(() {
      _stylePreset = preset;
      _hudVisible = true;
    });
    _warmupPhotos();
    _scheduleHudAutoHide(delayMs: 3000);
  }

  void _jumpRelative(int delta) {
    if (_backgroundPaused && _stage != _PlaybackStage.ending) {
      _resumeFromPause();
      return;
    }
    if (_stage != _PlaybackStage.playing) {
      return;
    }
    final nextIndex = _currentIndex + delta;
    if (nextIndex < 0 || nextIndex >= widget.album.photos.length) {
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    _stopLivePhotoPlayback(clearSlotMark: true);
    _stageElapsedMs.value = 0;
    _fadeElapsedMs.value = 0;
    setState(() {
      _outgoingIndex = _currentIndex;
      _currentIndex = nextIndex;
      _lastTickElapsed = null;
    });
    _playTransitionCue();
    _warmupPhotos();
    _syncActiveMotionForCurrentPhoto(allowRestartSamePhoto: true);
  }

  void _replay() {
    V3HapticsBridge.trigger('glass_switch');
    _hudHideTimer?.cancel();
    _stopLivePhotoPlayback(clearSlotMark: true);
    _stageElapsedMs.value = 0;
    _fadeElapsedMs.value = _crossFadeMs;
    setState(() {
      _stage = _PlaybackStage.intro;
      _currentIndex = 0;
      _outgoingIndex = null;
      _userPaused = false;
      _holdPaused = false;
      _backgroundPaused = false;
      _hudVisible = true;
      _replayEpoch += 1;
      _lastTickElapsed = null;
    });
    _syncWakelock(active: true);
    _syncMainTicker();
    _warmupPhotos();
    if (!SoundService.instance.isMuted.value) {
      if (_pendingBgmSwitch) {
        _pendingBgmSwitch = false;
        unawaited(
          SoundService.instance.switchAmbient(
            customAudioPath: _effectiveBgmPath,
          ),
        );
      } else {
        unawaited(SoundService.instance.resumeAmbient());
      }
    }
  }

  void _closePlayer() {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _stopLivePhotoPlayback();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final mediaSize = MediaQuery.sizeOf(context);
    final mediaPadding = MediaQuery.paddingOf(context);
    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final photos = widget.album.photos;
    const theaterOverlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
      systemNavigationBarColor: AppTheme.obsidianDeep,
      systemNavigationBarIconBrightness: Brightness.light,
    );

    if (photos.isEmpty) {
      return AnnotatedRegion<SystemUiOverlayStyle>(
        value: theaterOverlayStyle,
        child: Scaffold(
          backgroundColor: AppTheme.obsidianDeep,
          body: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 20,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 380),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 26,
                      vertical: 28,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(24),
                      color: const Color(0xFF1A1715),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.10),
                        width: 0.7,
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Container(
                          width: 54,
                          height: 54,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _kTheaterWarmGold.withValues(alpha: 0.16),
                            border: Border.all(
                              color: _kTheaterWarmGold.withValues(
                                alpha: 0.28,
                              ),
                              width: 0.7,
                            ),
                          ),
                          child: const Icon(
                            Icons.movie_filter_outlined,
                            size: 24,
                            color: _kTheaterWarmGold,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          '还没有可放映的照片',
                          textAlign: TextAlign.center,
                          style: AppTheme.chapterQuoteStyle.copyWith(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.viewerFg,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '先往这本相册里放进几张回忆，再来伴着光影与配乐慢慢重温。',
                          textAlign: TextAlign.center,
                          style: ThemeTypography.metaStyle(
                            fontSize: 12.5,
                            height: 1.55,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 20),
                        Semantics(
                          button: true,
                          excludeSemantics: true,
                          label: '返回画册',
                          child: SpringPressable(
                            onTap: _closePlayer,
                            borderRadius: 999,
                            rippleColor: _kTheaterWarmGold,
                            hapticCue: 'light_tap',
                            child: Container(
                              constraints: const BoxConstraints(minHeight: 44.0),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: const Color(0xFFF2EEE8),
                              ),
                              alignment: Alignment.center,
                              child: const Text(
                                '返回画册',
                                style: TextStyle(
                                  fontSize: 13.8,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF181614),
                                  letterSpacing: 0.6,
                                ),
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
      );
    }

    final currentPhoto = photos[_currentIndex.clamp(0, photos.length - 1)];
    final PhotoItem? outgoingPhoto =
        (_outgoingIndex != null && _outgoingIndex! < photos.length)
        ? photos[_outgoingIndex!]
        : null;

    final PhotoItem ambientPhoto = _stage == _PlaybackStage.intro
        ? (widget.album.coverPhotoOrNull ?? currentPhoto)
        : currentPhoto;
    // V11.2 强制锁暗夜影院主题态，保障底布、字幕、胶囊永不因亮图反色跳变
    final theme = AdaptivePhotoTheme.fromPhoto(
      ambientPhoto,
      atmosphere: ThemeAtmosphere.velvetDark,
    );
    final spec = AppWindowSpec.of(context);
    final bool isCompactH = spec.isCompactHeight;
    final bool showHud =
        _stage == _PlaybackStage.intro ||
        _stage == _PlaybackStage.ending ||
        _isPaused ||
        _hudVisible;
    final bool showResumePrompt =
        _backgroundPaused && _isPaused && _stage != _PlaybackStage.ending;
    final bool currentUsesFramedStage = _usesEditorialFramedStage(
      currentPhoto,
      mediaSize,
    );
    final bool freezeBackdropMotion =
        reduceMotion || _isPaused || _stage == _PlaybackStage.ending;
    final double hudHPad = spec.isTabletDevice ? 24.0 : 16.0;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: theaterOverlayStyle,
      child: PopScope(
        canPop: true,
        child: AnimatedBuilder(
          animation: _revealController,
          builder: (context, child) {
            final double revealT = reduceMotion
                ? 1.0
                : Curves.easeOutCubic.transform(_revealController.value);
            if (revealT >= 0.995) {
              return child!;
            }
            final origin =
                widget.originOffset ??
                Offset(mediaSize.width * 0.85, mediaSize.height * 0.55);
            return ClipPath(
              clipper: _CircularRevealClipper(
                center: origin,
                progress: revealT,
              ),
              child: child,
            );
          },
          child: Scaffold(
            backgroundColor: AppTheme.obsidianDeep,
            body: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _handleStageTap,
              onLongPressStart: (_) {
                if (_stage != _PlaybackStage.ending && !_backgroundPaused) {
                  _hudHideTimer?.cancel();
                  _stopLivePhotoPlayback(pauseBeforeDispose: true);
                  setState(() {
                    _holdPaused = true;
                    _hudVisible = true;
                    _lastTickElapsed = null;
                  });
                  _syncMainTicker();
                }
              },
              onLongPressEnd: (_) {
                if (_holdPaused) {
                  setState(() {
                    _holdPaused = false;
                    _lastTickElapsed = null;
                  });
                  _syncMainTicker();
                  _scheduleHudAutoHide(delayMs: 2000);
                  _syncActiveMotionForCurrentPhoto(allowRestartSamePhoto: true);
                }
              },
              onLongPressCancel: () {
                if (_holdPaused) {
                  setState(() {
                    _holdPaused = false;
                    _lastTickElapsed = null;
                  });
                  _syncMainTicker();
                  _scheduleHudAutoHide(delayMs: 2000);
                  _syncActiveMotionForCurrentPhoto(allowRestartSamePhoto: true);
                }
              },
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  // 1. 随图自适应暗夜 GPU 流光丝绸底布（三风格流光强度鲜明区隔）
                  SilkShaderCanvas(
                    theme: theme,
                    animate: !freezeBackdropMotion,
                    tiltListenable: freezeBackdropMotion
                        ? null
                        : TiltSensorService.instance.tilt,
                    tyndallIntensity: switch (_stylePreset) {
                      MemoryStylePreset.liquidDream => 0.78,
                      MemoryStylePreset.warmFilm => 0.44,
                      MemoryStylePreset.polaroid => 0.34,
                    },
                  ),

                  // 1b. 静态随图超低清弥散色温膜 + 四边轻柔径向暗角（零实时模糊卷积，彻底消除硬切线与上下死黑边）
                  Positioned.fill(
                    child: IgnorePointer(
                      child: _AmbientDiffusionBackdrop(
                        photo: ambientPhoto,
                        stylePreset: _stylePreset,
                        reduceMotion: reduceMotion,
                      ),
                    ),
                  ),

                  // 2. 暖光/液态梦境浮动散景光斑氛围
                  if (!reduceMotion &&
                      _stylePreset != MemoryStylePreset.polaroid)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: _BokehParticlesLayer(
                          paused: _isPaused || _stage == _PlaybackStage.ending,
                          tintColor: _stylePreset == MemoryStylePreset.liquidDream
                              ? theme.accent
                              : theme.warmGoldInk,
                          richMode:
                              _stylePreset == MemoryStylePreset.liquidDream,
                        ),
                      ),
                    ),

                  // 3. 主剧场舞台：片头 / 跨方向画框诗签与全屏影院 / 拍立得剧场与收尾拼墙
                  if (_stage == _PlaybackStage.intro)
                    _IntroOverlay(
                      album: widget.album,
                      elapsedMsListenable: _stageElapsedMs,
                      totalMs: _introDurationMs,
                      reduceMotion: reduceMotion,
                    )
                  else if (_stylePreset == MemoryStylePreset.polaroid)
                    Positioned.fill(
                      child: _PolaroidTheaterStage(
                        photos: photos,
                        currentIndex: _currentIndex,
                        stageElapsedMsListenable: _stageElapsedMs,
                        motionStateListenable: _motionState,
                        isEnding: _stage == _PlaybackStage.ending,
                        paused: _isPaused,
                        reduceMotion: reduceMotion,
                        logicalWidth: mediaSize.width,
                        devicePixelRatio: devicePixelRatio,
                        safeTop: mediaPadding.top + (isCompactH ? 68.0 : 76.0),
                        safeBottom:
                            mediaPadding.bottom + (isCompactH ? 58.0 : 66.0),
                        safeLeft: mediaPadding.left,
                        safeRight: mediaPadding.right,
                        replayEpoch: _replayEpoch,
                      ),
                    )
                  else
                    ..._buildWidescreenLayers(
                      viewportSize: mediaSize,
                      safePadding: mediaPadding,
                      devicePixelRatio: devicePixelRatio,
                      spec: spec,
                      theme: theme,
                      currentPhoto: currentPhoto,
                      outgoingPhoto: outgoingPhoto,
                      reduceMotion: reduceMotion,
                    ),

                  // 3b. 同向满幅全屏模式专属底部 148dp 护眼影院渐隐幕（跨方向与液态梦境物理隔离无需压幕）
                  if (_stage == _PlaybackStage.playing &&
                      _stylePreset == MemoryStylePreset.warmFilm &&
                      !currentUsesFramedStage)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: 148,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: <Color>[
                                Colors.transparent,
                                Color(0x660D0C0B),
                                Color(0xC40D0C0B),
                              ],
                              stops: <double>[0.0, 0.52, 1.0],
                            ),
                          ),
                        ),
                      ),
                    ),

                  // 左右边缘轻点切换上一张/下一张
                  if (_stage == _PlaybackStage.playing) ...<Widget>[
                    Positioned(
                      left: mediaPadding.left,
                      top: mediaPadding.top + 88,
                      bottom: mediaPadding.bottom + 88,
                      width: 60,
                      child: Semantics(
                        button: true,
                        label: '上一张',
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onTap: () => _jumpRelative(-1),
                        ),
                      ),
                    ),
                    Positioned(
                      right: mediaPadding.right,
                      top: mediaPadding.top + 88,
                      bottom: mediaPadding.bottom + 88,
                      width: 60,
                      child: Semantics(
                        button: true,
                        label: '下一张',
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onTap: () => _jumpRelative(1),
                        ),
                      ),
                    ),
                  ],

                  // 4. 同向全屏底部双行护眼微胶囊字幕（HUD 隐退时平滑微沉；跨方向与液态梦境已由独立诗签呈现，永不叠字）
                  if (_stage == _PlaybackStage.playing &&
                      _stylePreset == MemoryStylePreset.warmFilm &&
                      !currentUsesFramedStage)
                    AnimatedPositioned(
                      duration: reduceMotion
                          ? Duration.zero
                          : const Duration(milliseconds: 280),
                      curve: Curves.easeOutCubic,
                      left: 20.0 + mediaPadding.left,
                      right: 20.0 + mediaPadding.right,
                      bottom: showHud
                          ? mediaPadding.bottom + (isCompactH ? 62.0 : 70.0)
                          : mediaPadding.bottom + 26.0,
                      child: IgnorePointer(
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 640),
                            child: _CinemaSubtitleCapsule(
                              key: ValueKey<String>(
                                'sub_${currentPhoto.id}_$_replayEpoch',
                              ),
                              photo: currentPhoto,
                              accentColor: theme.warmGoldInk,
                              elapsedMsListenable: _stageElapsedMs,
                              reduceMotion: reduceMotion,
                            ),
                          ),
                        ),
                      ),
                    ),

                  // 5. 收尾遮罩、总诗句与主次分明重播/返回按钮（无黑边）
                  if (_stage == _PlaybackStage.ending)
                    _EndingOverlay(
                      album: widget.album,
                      totalHearts: widget.store.totalHearts(widget.album),
                      onReplay: _replay,
                      onClose: _closePlayer,
                      reduceMotion: reduceMotion,
                    ),

                  // 6. 后台/锁屏返回前台时的克制「轻触继续」液态玻璃胶囊
                  if (showResumePrompt)
                    Positioned.fill(
                      child: Center(
                        child: Semantics(
                          button: true,
                          label: '轻触继续放映',
                          child: SpringPressable(
                            key: const Key('theater_resume_prompt'),
                            onTap: _resumeFromPause,
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            hapticCue: 'light_tap',
                            child: LiquidGlassContainer(
                              borderRadius: 999,
                              isDark: true,
                              blurSigma: 0,
                              enableBlur: false,
                              fillColor: const Color(0xDC181513),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 22,
                                vertical: 12,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Icon(
                                    Icons.play_arrow_rounded,
                                    size: 20,
                                    color: theme.accent,
                                  ),
                                  const SizedBox(width: 8),
                                  const Text(
                                    '轻触继续',
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w500,
                                      letterSpacing: 1.4,
                                      color: AppTheme.viewerFg,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                  // 7a. 顶部极轻护眼渐变幕（随 HUD 柔和显隐，零硬切线）
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: mediaPadding.top + (isCompactH ? 76.0 : 90.0),
                    child: IgnorePointer(
                      child: AnimatedOpacity(
                        opacity: showHud ? 1.0 : 0.0,
                        duration: reduceMotion
                            ? Duration.zero
                            : const Duration(milliseconds: 280),
                        child: const DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: <Color>[
                                Color(0x880E0D0C),
                                Colors.transparent,
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                  // 7b. 顶部实时进度条 + 对称呼吸留白 + 暖炭描边连体工具岛
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      ignoring: !showHud,
                      child: AnimatedOpacity(
                        opacity: showHud ? 1.0 : 0.0,
                        duration: reduceMotion
                            ? Duration.zero
                            : const Duration(milliseconds: 280),
                        child: SafeArea(
                          bottom: false,
                          child: Center(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: spec.isTabletDevice
                                    ? 1080.0
                                    : double.infinity,
                              ),
                              child: Padding(
                                padding: EdgeInsets.fromLTRB(
                                  hudHPad,
                                  isCompactH ? 8 : 12,
                                  hudHPad,
                                  isCompactH ? 6 : 10,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    if (_stage == _PlaybackStage.playing &&
                                        photos.isNotEmpty)
                                      Padding(
                                        padding: EdgeInsets.only(
                                          bottom: isCompactH ? 6 : 10,
                                        ),
                                        child: _CinemaProgressBar(
                                          totalCount: photos.length,
                                          currentIndex: _currentIndex,
                                          elapsedMsListenable: _stageElapsedMs,
                                          photoDurationMs: _photoDurationMs,
                                        ),
                                      ),
                                    Row(
                                      children: <Widget>[
                                        ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            maxWidth: 108,
                                          ),
                                          child: Container(
                                            height: 36,
                                            alignment: Alignment.center,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 10,
                                            ),
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                              color: const Color(0x8C181513),
                                              border: Border.all(
                                                color: const Color(0x1FFFFFFF),
                                                width: 0.6,
                                              ),
                                            ),
                                            child: FittedBox(
                                              fit: BoxFit.scaleDown,
                                              child: Text(
                                                '${(_currentIndex + 1).toString().padLeft(2, '0')} / ${photos.length.toString().padLeft(2, '0')}',
                                                maxLines: 1,
                                                softWrap: false,
                                                textScaler:
                                                    MediaQuery.textScalerOf(
                                                      context,
                                                    ).clamp(
                                                      maxScaleFactor: 1.15,
                                                    ),
                                                style:
                                                    ThemeTypography.monoMetaStyle(
                                                      color: AppTheme.viewerFg,
                                                      fontSize: 11.5,
                                                      letterSpacing: 1.2,
                                                      fontWeight:
                                                          FontWeight.w500,
                                                    ),
                                              ),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Align(
                                            alignment: Alignment.centerRight,
                                            child: FittedBox(
                                              fit: BoxFit.scaleDown,
                                              alignment: Alignment.centerRight,
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: <Widget>[
                                                  _TheaterToolIsland(
                                                    children: <Widget>[
                                                      if (_canManageBgm)
                                                        ListenableBuilder(
                                                          listenable: widget
                                                              .libraryStore!,
                                                          builder: (
                                                            context,
                                                            _,
                                                          ) {
                                                            final bool
                                                            hasCustom =
                                                                _effectiveBgmPath !=
                                                                null;
                                                            return _IslandIconButton(
                                                              key: const Key(
                                                                'theater_bgm_btn',
                                                              ),
                                                              tooltip:
                                                                  '剧场配乐：$_effectiveBgmTitle',
                                                              icon: hasCustom
                                                                  ? Icons
                                                                        .music_note_rounded
                                                                  : Icons
                                                                        .music_note_outlined,
                                                              highlightColor:
                                                                  hasCustom
                                                                  ? theme.accent
                                                                  : null,
                                                              onPressed: () =>
                                                                  _openBgmSheet(
                                                                    theme,
                                                                  ),
                                                            );
                                                          },
                                                        ),
                                                      ValueListenableBuilder<
                                                        bool
                                                      >(
                                                        valueListenable:
                                                            SoundService
                                                                .instance
                                                                .isMuted,
                                                        builder: (
                                                          context,
                                                          muted,
                                                          _,
                                                        ) {
                                                          return _IslandIconButton(
                                                            tooltip: muted
                                                                ? '取消静音'
                                                                : '静音',
                                                            icon: muted
                                                                ? Icons
                                                                      .volume_off_rounded
                                                                : Icons
                                                                      .volume_up_rounded,
                                                            onPressed: () {
                                                              final bool
                                                              willUnmute =
                                                                  SoundService
                                                                      .instance
                                                                      .isMuted
                                                                      .value;
                                                              unawaited(
                                                                SoundService
                                                                    .instance
                                                                    .toggleMute(),
                                                              );
                                                              if (willUnmute &&
                                                                  !_isPaused &&
                                                                  _stage !=
                                                                      _PlaybackStage
                                                                          .ending) {
                                                                if (_pendingBgmSwitch) {
                                                                  _pendingBgmSwitch =
                                                                      false;
                                                                  unawaited(
                                                                    SoundService
                                                                        .instance
                                                                        .switchAmbient(
                                                                          customAudioPath:
                                                                              _effectiveBgmPath,
                                                                        ),
                                                                  );
                                                                } else {
                                                                  unawaited(
                                                                    SoundService
                                                                        .instance
                                                                        .resumeAmbient(),
                                                                  );
                                                                }
                                                              }
                                                              _wakeHud();
                                                            },
                                                          );
                                                        },
                                                      ),
                                                      _IslandIconButton(
                                                        key: const Key(
                                                          'theater_orientation_lock_btn',
                                                        ),
                                                        tooltip:
                                                            _orientationLock
                                                                .isLocked
                                                            ? '${_orientationLock.label}（点按解锁）'
                                                            : '锁定当前屏幕方向',
                                                        icon:
                                                            _orientationLock
                                                                .isLocked
                                                            ? Icons
                                                                  .screen_lock_rotation_rounded
                                                            : Icons
                                                                  .screen_rotation_rounded,
                                                        highlightColor:
                                                            _orientationLock
                                                                .isLocked
                                                            ? theme.accent
                                                            : null,
                                                        onPressed: () {
                                                          V3HapticsBridge.trigger(
                                                            'light_tap',
                                                          );
                                                          unawaited(
                                                            _toggleOrientationLock(),
                                                          );
                                                        },
                                                      ),
                                                      if (_stage ==
                                                          _PlaybackStage
                                                              .playing)
                                                        _IslandIconButton(
                                                          tooltip: _isPaused
                                                              ? '继续'
                                                              : '暂停',
                                                          icon: _isPaused
                                                              ? Icons
                                                                    .play_arrow_rounded
                                                              : Icons
                                                                    .pause_rounded,
                                                          onPressed:
                                                              _toggleUserPause,
                                                        ),
                                                    ],
                                                  ),
                                                  const SizedBox(width: 10),
                                                  _HudCloseCircleButton(
                                                    tooltip: '关闭回忆放映',
                                                    onPressed: _closePlayer,
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                  // 8. 底部安全区剧场风格切换悬浮胶囊（暖白实心高对比选中态 + >= 44dp 触控槽）
                  if (_stage != _PlaybackStage.ending)
                    Positioned(
                      left: 16.0 + mediaPadding.left,
                      right: 16.0 + mediaPadding.right,
                      bottom: mediaPadding.bottom + (isCompactH ? 8.0 : 12.0),
                      child: IgnorePointer(
                        ignoring: !showHud,
                        child: AnimatedOpacity(
                          opacity: showHud ? 1.0 : 0.0,
                          duration: reduceMotion
                              ? Duration.zero
                              : const Duration(milliseconds: 280),
                          child: Center(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Stack(
                                alignment: Alignment.center,
                                children: <Widget>[
                                  Positioned(
                                    left: 0,
                                    right: 0,
                                    height: 38,
                                    child: IgnorePointer(
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          color: const Color(0xA6181513),
                                          border: Border.all(
                                            color: const Color(0x1FFFFFFF),
                                            width: 0.6,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: MemoryStylePreset.values.map((
                                        preset,
                                      ) {
                                        final selected =
                                            _stylePreset == preset;
                                        return Semantics(
                                          button: true,
                                          selected: selected,
                                          excludeSemantics: true,
                                          label: preset.label,
                                          child: GestureDetector(
                                            behavior: HitTestBehavior.opaque,
                                            onTap: () => _switchStyle(preset),
                                            child: ConstrainedBox(
                                              constraints:
                                                  const BoxConstraints(
                                                    minHeight: 44.0,
                                                  ),
                                              child: Center(
                                                widthFactor: 1.0,
                                                child: AnimatedContainer(
                                                  duration: reduceMotion
                                                      ? Duration.zero
                                                      : AppMotion.quickSwitch,
                                                  curve: AppMotion.switchCurve,
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 13,
                                                        vertical: 6.5,
                                                      ),
                                                  decoration: BoxDecoration(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          999,
                                                        ),
                                                    color: selected
                                                        ? const Color(
                                                            0xFFF2EEE8,
                                                          )
                                                        : Colors.transparent,
                                                  ),
                                                  child: Text(
                                                    preset.label,
                                                    textScaler:
                                                        MediaQuery.textScalerOf(
                                                          context,
                                                        ).clamp(
                                                          maxScaleFactor: 1.2,
                                                        ),
                                                    style:
                                                        ThemeTypography.metaStyle(
                                                          fontSize: 11.8,
                                                          fontWeight: selected
                                                              ? FontWeight.w600
                                                              : FontWeight.w400,
                                                          color: selected
                                                              ? const Color(
                                                                  0xFF181614,
                                                                )
                                                              : const Color(
                                                                  0xC2F5EFE8,
                                                                ),
                                                        ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        );
                                      }).toList(growable: false),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                  if (_isPaused &&
                      !showResumePrompt &&
                      _stage == _PlaybackStage.playing)
                    Positioned(
                      top: mediaPadding.top + (isCompactH ? 70.0 : 78.0),
                      left: mediaPadding.left,
                      right: mediaPadding.right,
                      child: IgnorePointer(
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: const Color(0xB8181513),
                              border: Border.all(
                                color: const Color(0x1FFFFFFF),
                                width: 0.6,
                              ),
                            ),
                            child: const Text(
                              '已暂停',
                              style: TextStyle(
                                fontSize: 12,
                                color: AppTheme.viewerFg,
                                letterSpacing: 1.5,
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
        ),
      ),
    );
  }

  bool _usesEditorialFramedStage(PhotoItem photo, Size viewport) {
    if (_stylePreset == MemoryStylePreset.liquidDream) {
      return true;
    }
    final bool isLandscapeViewport = viewport.width > viewport.height;
    final double aspect = PhotoZoomRoute.resolvePhotoAspect(
      photo,
    ).clamp(0.45, 2.2);
    final bool isPhotoWide = photo.isLandscape || aspect >= 1.12;
    return (isLandscapeViewport && !isPhotoWide) ||
        (!isLandscapeViewport && isPhotoWide);
  }

  List<Widget> _buildWidescreenLayers({
    required Size viewportSize,
    required EdgeInsets safePadding,
    required double devicePixelRatio,
    required AppWindowSpec spec,
    required AdaptivePhotoTheme theme,
    required PhotoItem currentPhoto,
    required PhotoItem? outgoingPhoto,
    required bool reduceMotion,
  }) {
    final List<Widget> layers = <Widget>[];

    if (outgoingPhoto != null) {
      final outgoingLayer = _CinemaMotionLayer(
        key: ValueKey<String>('cinema_${outgoingPhoto.id}_$_replayEpoch'),
        photo: outgoingPhoto,
        index: _outgoingIndex!,
        stylePreset: _stylePreset,
        useEditorialFramedStage: _usesEditorialFramedStage(
          outgoingPhoto,
          viewportSize,
        ),
        theme: theme,
        spec: spec,
        safePadding: safePadding,
        isCurrentActive: false,
        paused: _isPaused,
        reduceMotion: reduceMotion,
        logicalWidth: viewportSize.width,
        devicePixelRatio: devicePixelRatio,
        motionStateListenable: _motionState,
        elapsedMsListenable: _stageElapsedMs,
      );
      layers.add(
        Positioned.fill(
          key: ValueKey<String>('out_${outgoingPhoto.id}_$_replayEpoch'),
          child: FadeTransition(
            opacity: _fadeOutOpacity,
            child: outgoingLayer,
          ),
        ),
      );
    }

    final currentLayer = _CinemaMotionLayer(
      key: ValueKey<String>('cinema_${currentPhoto.id}_$_replayEpoch'),
      photo: currentPhoto,
      index: _currentIndex,
      stylePreset: _stylePreset,
      useEditorialFramedStage: _usesEditorialFramedStage(
        currentPhoto,
        viewportSize,
      ),
      theme: theme,
      spec: spec,
      safePadding: safePadding,
      isCurrentActive: _stage == _PlaybackStage.playing,
      paused: _isPaused,
      reduceMotion: reduceMotion,
      logicalWidth: viewportSize.width,
      devicePixelRatio: devicePixelRatio,
      motionStateListenable: _motionState,
      elapsedMsListenable: _stageElapsedMs,
    );

    layers.add(
      Positioned.fill(
        key: ValueKey<String>('in_${currentPhoto.id}_$_replayEpoch'),
        child: outgoingPhoto != null
            ? FadeTransition(opacity: _fadeInOpacity, child: currentLayer)
            : currentLayer,
      ),
    );

    if (!reduceMotion && outgoingPhoto != null) {
      layers.add(
        Positioned.fill(
          child: IgnorePointer(
            child: _WarmLightLeakTransition(
              stylePreset: _stylePreset,
              fadeElapsedMsListenable: _fadeElapsedMs,
              crossFadeMs: _crossFadeMs,
            ),
          ),
        ),
      );
    }

    return layers;
  }
}

class _CircularRevealClipper extends CustomClipper<Path> {
  const _CircularRevealClipper({required this.center, required this.progress});

  final Offset center;
  final double progress;

  @override
  Path getClip(Size size) {
    final maxDx = math.max(center.dx, size.width - center.dx);
    final maxDy = math.max(center.dy, size.height - center.dy);
    final maxRadius = math.sqrt(maxDx * maxDx + maxDy * maxDy);
    final radius = 28.0 + (maxRadius - 28.0) * progress;
    return Path()..addOval(Rect.fromCircle(center: center, radius: radius));
  }

  @override
  bool shouldReclip(covariant _CircularRevealClipper oldClipper) {
    return oldClipper.progress != progress || oldClipper.center != center;
  }
}

/// V11.2 静态随图超低清弥散色温膜 + 轻柔四边径向暗角：
/// 采用 `ResizeImage(width: 28)` + `FilterQuality.medium` 双线性柔化放大与暗暖柔罩，
/// 彻底零实时模糊卷积（120fps 满帧），仅在切图时随 `FadeTransition` 平滑溶变。
class _AmbientDiffusionBackdrop extends StatelessWidget {
  const _AmbientDiffusionBackdrop({
    required this.photo,
    required this.stylePreset,
    required this.reduceMotion,
  });

  final PhotoItem photo;
  final MemoryStylePreset stylePreset;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    final ImageProvider<Object> provider = photo.isAnimatedImage
        ? FirstFrameImageProvider(
            photo.assetPath,
            targetWidth: 28,
          )
        : ResizeImage(
            PhotoImageProviders.resolveBase(photo.assetPath),
            width: 28,
            allowUpscaling: false,
          );
    final Color scrimTint = stylePreset == MemoryStylePreset.liquidDream
        ? const Color(0xBE12100E)
        : const Color(0xCC12100E);

    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          AnimatedSwitcher(
            duration: Duration(milliseconds: reduceMotion ? 0 : 520),
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeIn,
            child: SizedBox.expand(
              key: ValueKey<String>('amb_${photo.id}'),
              child: Image(
                image: provider,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                filterQuality: FilterQuality.medium,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
            ),
          ),
          ColoredBox(color: scrimTint),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment.center,
                radius: 1.08,
                colors: <Color>[
                  Colors.transparent,
                  Color(0x280C0B0A),
                  Color(0x520C0B0A),
                ],
                stops: <double>[0.35, 0.78, 1.0],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 顶部实时播放进度条：`<= 16` 张分段实时线性填充，`> 16` 张切换连续丝绸单轨。
class _CinemaProgressBar extends StatelessWidget {
  const _CinemaProgressBar({
    required this.totalCount,
    required this.currentIndex,
    required this.elapsedMsListenable,
    required this.photoDurationMs,
  });

  final int totalCount;
  final int currentIndex;
  final ValueListenable<int> elapsedMsListenable;
  final int photoDurationMs;

  @override
  Widget build(BuildContext context) {
    if (totalCount <= 0) return const SizedBox.shrink();

    if (totalCount > 16) {
      return RepaintBoundary(
        child: ValueListenableBuilder<int>(
          valueListenable: elapsedMsListenable,
          builder: (context, elapsedMs, _) {
            final double segProgress = (elapsedMs / photoDurationMs).clamp(
              0.0,
              1.0,
            );
            final double totalProgress =
                ((currentIndex + segProgress) / totalCount).clamp(0.0, 1.0);
            return SizedBox(
              height: 6,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final double trackW = constraints.maxWidth;
                  final double dotX = (trackW * totalProgress - 3.0).clamp(
                    0.0,
                    math.max(0.0, trackW - 6.0),
                  );
                  return Stack(
                    alignment: Alignment.centerLeft,
                    children: <Widget>[
                      Container(
                        height: 2.5,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(99),
                          color: Colors.white.withValues(alpha: 0.18),
                        ),
                      ),
                      FractionallySizedBox(
                        widthFactor: totalProgress,
                        child: Container(
                          height: 2.5,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(99),
                            color: AppTheme.viewerFg.withValues(alpha: 0.90),
                          ),
                        ),
                      ),
                      Positioned(
                        left: dotX,
                        child: Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: AppTheme.viewerFg,
                            boxShadow: <BoxShadow>[
                              BoxShadow(
                                color: _kTheaterWarmGold.withValues(
                                  alpha: 0.65,
                                ),
                                blurRadius: 6,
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
          },
        ),
      );
    }

    return RepaintBoundary(
      child: Row(
        children: <Widget>[
          for (int i = 0; i < totalCount; i++)
            Expanded(
              child: Container(
                height: 2.5,
                margin: EdgeInsets.only(right: i == totalCount - 1 ? 0 : 4),
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(99),
                  color: Colors.white.withValues(alpha: 0.18),
                ),
                child: i < currentIndex
                    ? ColoredBox(
                        color: AppTheme.viewerFg.withValues(alpha: 0.62),
                      )
                    : i == currentIndex
                    ? ValueListenableBuilder<int>(
                        valueListenable: elapsedMsListenable,
                        builder: (context, elapsedMs, _) {
                          final double progress = (elapsedMs / photoDurationMs)
                              .clamp(0.0, 1.0);
                          return FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: progress,
                            child: ColoredBox(
                              color: AppTheme.viewerFg.withValues(alpha: 0.94),
                            ),
                          );
                        },
                      )
                    : const SizedBox.shrink(),
              ),
            ),
        ],
      ),
    );
  }
}

/// 顶栏右侧暖炭描边连体药丸工具岛（视觉高 38dp 精致紧凑，外层触控槽 44dp 兼容全尺寸热区）。
class _TheaterToolIsland extends StatelessWidget {
  const _TheaterToolIsland({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.center,
      children: <Widget>[
        Positioned(
          left: 0,
          right: 0,
          height: 38,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: const Color(0x8C181513),
                border: Border.all(color: const Color(0x1FFFFFFF), width: 0.6),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (int i = 0; i < children.length; i++) ...<Widget>[
                if (i > 0)
                  Container(
                    width: 0.6,
                    height: 14,
                    color: Colors.white.withValues(alpha: 0.14),
                  ),
                children[i],
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _IslandIconButton extends StatelessWidget {
  const _IslandIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.highlightColor,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final Color? highlightColor;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: SpringPressable(
          onTap: onPressed,
          borderRadius: 999,
          rippleColor: highlightColor ?? _kTheaterWarmGold,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: Icon(
                icon,
                size: 18,
                color: highlightColor ?? AppTheme.viewerFg,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HudCloseCircleButton extends StatelessWidget {
  const _HudCloseCircleButton({
    required this.tooltip,
    required this.onPressed,
  });

  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: SpringPressable(
          onTap: onPressed,
          borderRadius: 999,
          rippleColor: _kTheaterWarmGold,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0x8C181513),
                  border: Border.all(
                    color: const Color(0x1FFFFFFF),
                    width: 0.6,
                  ),
                ),
                child: const Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: AppTheme.viewerFg,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 剧场实况静音纹理平滑淡入/淡出覆层：
/// 仅在原生发出 `first_frame` 后挂载，零首帧黑闪，并以 120ms `AnimatedOpacity` 过渡。
class _TheaterTextureFadeOverlay extends StatefulWidget {
  const _TheaterTextureFadeOverlay({
    super.key,
    required this.textureId,
    required this.aspectRatio,
    required this.fit,
    required this.visible,
    required this.reduceMotion,
  });

  final int textureId;
  final double aspectRatio;
  final BoxFit fit;
  final bool visible;
  final bool reduceMotion;

  @override
  State<_TheaterTextureFadeOverlay> createState() =>
      _TheaterTextureFadeOverlayState();
}

class _TheaterTextureFadeOverlayState
    extends State<_TheaterTextureFadeOverlay> {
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
  void didUpdateWidget(covariant _TheaterTextureFadeOverlay oldWidget) {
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

    final Widget textureWidget;
    if (widget.fit == BoxFit.cover) {
      textureWidget = FittedBox(
        fit: BoxFit.cover,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
          width: safeAspect * 1000.0,
          height: 1000.0,
          child: Texture(
            textureId: widget.textureId,
            filterQuality: FilterQuality.medium,
          ),
        ),
      );
    } else {
      textureWidget = Center(
        child: AspectRatio(
          aspectRatio: safeAspect,
          child: Texture(
            textureId: widget.textureId,
            filterQuality: FilterQuality.medium,
          ),
        ),
      );
    }

    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: _opacity,
        duration: widget.reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: textureWidget,
      ),
    );
  }
}

/// 宽银幕影院运镜层（V11.2 零黑边 · 跨方向画框诗签 · 三风格区隔版）：
/// - 同向暖光胶片：满幅沉浸 + 人脸感知 Ken Burns + 35mm 暖琥珀曝光呼入；
/// - 跨方向（横屏播竖照/方照、竖屏播横照）与液态梦境：
///   - 横屏：左精装画框（58%）+ 右独立叙事诗签（38%），Ken Burns 严格约束框内 `1.00→1.07` 零斩首，字幕物理隔离永不叠字；
///   - 竖屏：上精装横幅画框 + 下独立叙事留白区；
///   - 液态梦境：悬浮 `24dp` 圆角随图主色外发光流光画卡。
class _CinemaMotionLayer extends StatefulWidget {
  const _CinemaMotionLayer({
    super.key,
    required this.photo,
    required this.index,
    required this.stylePreset,
    required this.useEditorialFramedStage,
    required this.theme,
    required this.spec,
    required this.safePadding,
    required this.isCurrentActive,
    required this.paused,
    required this.reduceMotion,
    required this.logicalWidth,
    required this.devicePixelRatio,
    required this.motionStateListenable,
    required this.elapsedMsListenable,
  });

  final PhotoItem photo;
  final int index;
  final MemoryStylePreset stylePreset;
  final bool useEditorialFramedStage;
  final AdaptivePhotoTheme theme;
  final AppWindowSpec spec;
  final EdgeInsets safePadding;
  final bool isCurrentActive;
  final bool paused;
  final bool reduceMotion;
  final double logicalWidth;
  final double devicePixelRatio;
  final ValueListenable<_TheaterMotionState> motionStateListenable;
  final ValueListenable<int> elapsedMsListenable;

  @override
  State<_CinemaMotionLayer> createState() => _CinemaMotionLayerState();
}

class _CinemaMotionLayerState extends State<_CinemaMotionLayer>
    with SingleTickerProviderStateMixin {
  static const int _motionDurationMs = 4600;
  static const double _exposureWindowFraction = 420.0 / _motionDurationMs;

  late final AnimationController _motionController;
  late final Listenable _transformListenable;
  Offset _frozenTilt = Offset.zero;

  @override
  void initState() {
    super.initState();
    _motionController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: _motionDurationMs),
    );
    _transformListenable = Listenable.merge(<Listenable>[
      _motionController,
      TiltSensorService.instance.tilt,
    ]);
    if (!widget.reduceMotion && !widget.paused) {
      _frozenTilt = TiltSensorService.instance.tilt.value;
      _motionController.forward();
    } else if (widget.reduceMotion) {
      _motionController.value = 1.0;
    }
  }

  @override
  void didUpdateWidget(covariant _CinemaMotionLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.reduceMotion) {
      _motionController.value = 1.0;
      return;
    }
    if (widget.paused != oldWidget.paused) {
      if (widget.paused) {
        _frozenTilt = TiltSensorService.instance.tilt.value;
        _motionController.stop();
      } else if (_motionController.value < 1.0) {
        _motionController.forward();
      }
    }
  }

  @override
  void dispose() {
    _motionController.dispose();
    super.dispose();
  }

  Widget _buildMediaContent({
    required ImageProvider provider,
    required BoxFit imageFit,
  }) {
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        SizedBox.expand(
          child: Image(
            image: provider,
            fit: imageFit,
            alignment: widget.photo.hasFaceFocus
                ? widget.photo.smartAlignment
                : Alignment.center,
            gaplessPlayback: true,
          ),
        ),
        if (widget.isCurrentActive &&
            widget.photo.isLivePhoto &&
            widget.photo.hasLocalMotionVideo &&
            !widget.reduceMotion)
          ValueListenableBuilder<_TheaterMotionState>(
            valueListenable: widget.motionStateListenable,
            builder: (context, motion, _) {
              if (!motion.mountTexture ||
                  motion.textureId == null ||
                  motion.photoId != widget.photo.id ||
                  motion.photoIndex != widget.index) {
                return const SizedBox.shrink();
              }
              final double aspect =
                  motion.videoAspectRatio ??
                  PhotoZoomRoute.resolvePhotoAspect(widget.photo);
              return Positioned.fill(
                child: _TheaterTextureFadeOverlay(
                  key: ValueKey<int>(motion.textureId!),
                  textureId: motion.textureId!,
                  aspectRatio: aspect,
                  fit: imageFit,
                  visible: motion.isPlaying && motion.hasFirstFrame,
                  reduceMotion: widget.reduceMotion,
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _buildFramedPhotoCanvas({
    required Widget mediaContent,
    required double photoAspect,
    required bool isDream,
  }) {
    final double frameRadius = isDream ? 24.0 : 16.0;
    final Color glowAccent = widget.theme.accent;
    final Color exposureTint = isDream
        ? const Color(0xFFF5DDE6)
        : const Color(0xFFF6DEC2);

    return LayoutBuilder(
      builder: (context, box) {
        final double maxW = math.max(80.0, box.maxWidth);
        final double maxH = math.max(80.0, box.maxHeight);
        double frameW = maxW;
        double frameH = frameW / photoAspect;
        if (frameH > maxH) {
          frameH = maxH;
          frameW = frameH * photoAspect;
        }
        frameW = frameW.clamp(60.0, maxW);
        frameH = frameH.clamp(60.0, maxH);

        return Center(
          child: Container(
            key: ValueKey<String>(
              isDream
                  ? 'theater_dream_frame_${widget.photo.id}'
                  : 'theater_editorial_frame_${widget.photo.id}',
            ),
            width: frameW,
            height: frameH,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(frameRadius),
              boxShadow: isDream
                  ? <BoxShadow>[
                      BoxShadow(
                        color: glowAccent.withValues(alpha: 0.24),
                        blurRadius: 42,
                        spreadRadius: 2,
                      ),
                      const BoxShadow(
                        color: Color(0x52080706),
                        blurRadius: 30,
                        offset: Offset(0, 14),
                      ),
                    ]
                  : const <BoxShadow>[
                      BoxShadow(
                        color: Color(0x55080706),
                        blurRadius: 36,
                        offset: Offset(0, 14),
                      ),
                    ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(frameRadius),
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  AnimatedBuilder(
                    animation: (widget.reduceMotion || widget.paused)
                        ? _motionController
                        : _transformListenable,
                    child: mediaContent,
                    builder: (context, child) {
                      double scale = 1.0;
                      double driftX = 0.0;
                      double driftY = 0.0;
                      if (!widget.reduceMotion) {
                        final double eased = Curves.easeInOutSine.transform(
                          _motionController.value.clamp(0.0, 1.0),
                        );
                        final Offset tilt = widget.paused
                            ? _frozenTilt
                            : (_frozenTilt =
                                  TiltSensorService.instance.tilt.value);
                        // 精装画框内克制 1.00 -> 1.07 慢推，严格在 ClipRRect 内零斩首、零溢画
                        scale = 1.0 + 0.07 * eased;
                        driftX = tilt.dx * 3.0;
                        driftY = tilt.dy * 2.5;
                      }
                      return Transform.translate(
                        offset: Offset(driftX, driftY),
                        child: Transform.scale(scale: scale, child: child),
                      );
                    },
                  ),
                  if (!widget.reduceMotion)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: AnimatedBuilder(
                          animation: _motionController,
                          builder: (context, _) {
                            final double t = _motionController.value;
                            if (t >= _exposureWindowFraction) {
                              return const SizedBox.shrink();
                            }
                            final double progress = (t / _exposureWindowFraction)
                                .clamp(0.0, 1.0);
                            final double alpha =
                                0.16 *
                                (1.0 - Curves.easeOutCubic.transform(progress));
                            if (alpha <= 0.002) {
                              return const SizedBox.shrink();
                            }
                            return DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: RadialGradient(
                                  center: const Alignment(0.0, -0.1),
                                  radius: 1.1,
                                  colors: <Color>[
                                    exposureTint.withValues(alpha: alpha),
                                    Colors.transparent,
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  // 画框极细受光描边
                  Positioned.fill(
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(frameRadius),
                          border: Border.all(
                            color: isDream
                                ? const Color(0x36FFFFFF)
                                : const Color(0x24F5EFE8),
                            width: isDream ? 0.85 : 0.65,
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
      },
    );
  }

  Widget _buildEditorialNarrativeNote({
    required bool horizontalLayout,
    required bool isCompactH,
    required bool isDream,
  }) {
    final PhotoItem photo = widget.photo;
    final String eyebrow = <String>[
      photo.timeLabel.trim(),
      photo.location.trim(),
    ].where((s) => s.isNotEmpty).join(' · ');
    final String captionText = photo.caption.trim().isNotEmpty
        ? photo.caption.trim()
        : '此刻的光影碎片';
    final String exifTag = FilmExifHelper.tagFor(photo).trim();
    final Color ruleColor = isDream
        ? widget.theme.accent
        : widget.theme.warmGoldInk;
    final TextAlign align = horizontalLayout
        ? TextAlign.left
        : TextAlign.center;
    final CrossAxisAlignment crossAlign = horizontalLayout
        ? CrossAxisAlignment.start
        : CrossAxisAlignment.center;

    return LayoutBuilder(
      builder: (context, noteConstraints) {
        final double availH = noteConstraints.maxHeight.isFinite
            ? noteConstraints.maxHeight
            : 220.0;
        final bool tightPortraitNote = !horizontalLayout && availH < 168.0;
        final int captionMaxLines;
        if (!horizontalLayout) {
          if (availH < 126.0) {
            captionMaxLines = 2;
          } else if (availH < 176.0) {
            captionMaxLines = 3;
          } else {
            captionMaxLines = 4;
          }
        } else {
          captionMaxLines = isCompactH ? 3 : 4;
        }
        final double verticalGap = (isCompactH || tightPortraitNote)
            ? 6.0
            : 12.0;
        final TextStyle captionStyle = AppTheme.chapterQuoteStyle.copyWith(
          fontSize: horizontalLayout
              ? (isCompactH ? 15.8 : 19.0)
              : ((isCompactH || tightPortraitNote) ? 14.2 : 16.5),
          height: tightPortraitNote ? 1.48 : 1.62,
          letterSpacing: 0.7,
          color: AppTheme.viewerFg,
          shadows: _kEditorialTextShadows,
        );

        return Align(
          alignment: horizontalLayout
              ? Alignment.centerLeft
              : Alignment.topCenter,
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.18,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: crossAlign,
                children: <Widget>[
                  Container(
                    width: 22,
                    height: 1.2,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(99),
                      color: ruleColor.withValues(alpha: 0.88),
                    ),
                  ),
                  if (eyebrow.isNotEmpty) ...<Widget>[
                    SizedBox(height: verticalGap),
                    Text(
                      eyebrow,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: align,
                      style: ThemeTypography.monoMetaStyle(
                        fontSize: (isCompactH || tightPortraitNote)
                            ? 11.0
                            : 12.0,
                        letterSpacing: 1.4,
                        color: ruleColor.withValues(alpha: 0.94),
                        fontWeight: FontWeight.w500,
                      ).copyWith(shadows: _kEditorialTextShadows),
                    ),
                  ],
                  SizedBox(height: verticalGap),
                  widget.isCurrentActive
                      ? _FocusRevealSubtitle(
                          text: captionText,
                          elapsedMsListenable: widget.elapsedMsListenable,
                          reduceMotion: widget.reduceMotion,
                          textAlign: align,
                          style: captionStyle,
                          maxLines: captionMaxLines,
                        )
                      : Text(
                          captionText,
                          textAlign: align,
                          maxLines: captionMaxLines,
                          overflow: TextOverflow.ellipsis,
                          style: captionStyle,
                        ),
                  if (exifTag.isNotEmpty) ...<Widget>[
                    SizedBox(
                      height: (isCompactH || tightPortraitNote) ? 6.0 : 14.0,
                    ),
                    Text(
                      exifTag,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: align,
                      style: ThemeTypography.monoMetaStyle(
                        fontSize: 10.6,
                        letterSpacing: 1.1,
                        color: AppTheme.viewerFgMuted,
                      ).copyWith(shadows: _kEditorialTextShadows),
                    ),
                  ],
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
    final bool allowAnimatedImage =
        widget.photo.isAnimatedImage &&
        widget.isCurrentActive &&
        !widget.paused &&
        !widget.reduceMotion;

    final ImageProvider provider = allowAnimatedImage
        ? PhotoImageProviders.forTier(
            widget.photo.assetPath,
            tier: PhotoDecodeTier.fullHero,
            logicalScreenWidth: widget.logicalWidth,
            devicePixelRatio: widget.devicePixelRatio,
          )
        : PhotoImageProviders.stillForTier(
            widget.photo.assetPath,
            tier: PhotoDecodeTier.fullHero,
            logicalScreenWidth: widget.logicalWidth,
            devicePixelRatio: widget.devicePixelRatio,
            isAnimated: widget.photo.isAnimatedImage,
            sha256: widget.photo.sha256,
          );

    if (widget.useEditorialFramedStage) {
      final bool isDream = widget.stylePreset == MemoryStylePreset.liquidDream;
      final bool isCompactH = widget.spec.isCompactHeight;
      final double photoAspect = PhotoZoomRoute.resolvePhotoAspect(
        widget.photo,
      ).clamp(0.48, 2.15);
      final Widget mediaContent = _buildMediaContent(
        provider: provider,
        imageFit: BoxFit.cover,
      );

      final double topSafe =
          widget.safePadding.top + (isCompactH ? 68.0 : 76.0);
      final double bottomSafe =
          widget.safePadding.bottom + (isCompactH ? 58.0 : 68.0);
      final double hPad = widget.spec.isTabletDevice
          ? 36.0
          : (isCompactH ? 20.0 : 24.0);

      return Padding(
        padding: EdgeInsets.fromLTRB(
          hPad + widget.safePadding.left,
          topSafe,
          hPad + widget.safePadding.right,
          bottomSafe,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1120),
            child: LayoutBuilder(
              builder: (context, stageConstraints) {
                final bool horizontalSplit =
                    stageConstraints.maxWidth > stageConstraints.maxHeight &&
                    stageConstraints.maxWidth >= 500.0;

                if (horizontalSplit) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      Expanded(
                        flex: 58,
                        child: _buildFramedPhotoCanvas(
                          mediaContent: mediaContent,
                          photoAspect: photoAspect,
                          isDream: isDream,
                        ),
                      ),
                      SizedBox(width: isCompactH ? 20 : 32),
                      Expanded(
                        flex: 38,
                        child: _buildEditorialNarrativeNote(
                          horizontalLayout: true,
                          isCompactH: isCompactH,
                          isDream: isDream,
                        ),
                      ),
                    ],
                  );
                }

                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Expanded(
                      flex: 62,
                      child: _buildFramedPhotoCanvas(
                        mediaContent: mediaContent,
                        photoAspect: photoAspect,
                        isDream: isDream,
                      ),
                    ),
                    SizedBox(height: isCompactH ? 12 : 22),
                    Expanded(
                      flex: 34,
                      child: _buildEditorialNarrativeNote(
                        horizontalLayout: false,
                        isCompactH: isCompactH,
                        isDream: isDream,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
    }

    // 同向满幅全屏沉浸（暖光胶片）
    final Size viewportSize = MediaQuery.sizeOf(context);
    final TheaterKenBurnsPlan kenBurnsPlan = TheaterKenBurnsPlan.forPhoto(
      widget.photo,
      index: widget.index,
      viewportSize: viewportSize,
    );
    final Widget mediaContent = _buildMediaContent(
      provider: provider,
      imageFit: BoxFit.cover,
    );
    const Color exposureTint = Color(0xFFF6DEC2);

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Positioned.fill(
          child: AnimatedBuilder(
            animation: (widget.reduceMotion || widget.paused)
                ? _motionController
                : _transformListenable,
            child: mediaContent,
            builder: (context, child) {
              double scale = 1.0;
              double driftX = 0.0;
              double driftY = 0.0;
              if (!widget.reduceMotion) {
                final double t = _motionController.value.clamp(0.0, 1.0);
                final Offset tilt = widget.paused
                    ? _frozenTilt
                    : (_frozenTilt = TiltSensorService.instance.tilt.value);
                final frame = kenBurnsPlan.evaluate(t);
                scale = frame.scale;
                driftX = frame.offset.dx + tilt.dx * 6.0;
                driftY = frame.offset.dy + tilt.dy * 4.0;
              }
              return Transform.translate(
                offset: Offset(driftX, driftY),
                child: Transform.scale(scale: scale, child: child),
              );
            },
          ),
        ),
        // 35mm 柔暖胶片曝光呼入（前 420ms 暖琥珀微光晕 alpha 0.18 → 0）
        if (!widget.reduceMotion)
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _motionController,
                builder: (context, _) {
                  final double t = _motionController.value;
                  if (t >= _exposureWindowFraction) {
                    return const SizedBox.shrink();
                  }
                  final double progress = (t / _exposureWindowFraction).clamp(
                    0.0,
                    1.0,
                  );
                  final double exposureAlpha =
                      0.18 * (1.0 - Curves.easeOutCubic.transform(progress));
                  if (exposureAlpha <= 0.002) {
                    return const SizedBox.shrink();
                  }
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: const Alignment(0.0, -0.08),
                        radius: 1.15,
                        colors: <Color>[
                          exposureTint.withValues(alpha: exposureAlpha),
                          exposureTint.withValues(alpha: exposureAlpha * 0.45),
                          Colors.transparent,
                        ],
                        stops: const <double>[0.0, 0.55, 1.0],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        // 轻柔 35mm 胶片径向暗角（绝不生硬压黑边）
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0.0, -0.08),
                  radius: 1.12,
                  colors: <Color>[
                    widget.theme.warmGoldInk.withValues(alpha: 0.05),
                    Colors.transparent,
                    Colors.black.withValues(alpha: 0.28),
                  ],
                  stops: const <double>[0.0, 0.56, 1.0],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 同向满幅沉浸模式专属双行微胶囊护眼字幕（带双层柔和字影与暖金眉标）。
class _CinemaSubtitleCapsule extends StatelessWidget {
  const _CinemaSubtitleCapsule({
    super.key,
    required this.photo,
    required this.accentColor,
    required this.elapsedMsListenable,
    required this.reduceMotion,
  });

  final PhotoItem photo;
  final Color accentColor;
  final ValueListenable<int> elapsedMsListenable;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    final String eyebrow = <String>[
      photo.timeLabel.trim(),
      photo.location.trim(),
    ].where((s) => s.isNotEmpty).join(' · ');
    final String caption = photo.caption.trim();

    if (eyebrow.isEmpty && caption.isEmpty) {
      return const SizedBox.shrink();
    }

    final TextStyle mainStyle = AppTheme.captionLightStyle.copyWith(
      fontSize: 15.2,
      height: 1.4,
      letterSpacing: 0.9,
      color: AppTheme.viewerFg,
      shadows: const <Shadow>[
        Shadow(
          color: Color(0x99000000),
          blurRadius: 6,
          offset: Offset(0, 1),
        ),
        Shadow(
          color: Color(0x55000000),
          blurRadius: 14,
          offset: Offset(0, 2),
        ),
      ],
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: const Color(0x94161412),
        border: Border.all(color: const Color(0x1AFFFFFF), width: 0.6),
      ),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.15,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (eyebrow.isNotEmpty)
              Text(
                eyebrow,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: ThemeTypography.monoMetaStyle(
                  fontSize: 11.2,
                  letterSpacing: 1.3,
                  color: accentColor.withValues(alpha: 0.94),
                  fontWeight: FontWeight.w500,
                ).copyWith(shadows: _kEditorialTextShadows),
              ),
            if (eyebrow.isNotEmpty && caption.isNotEmpty)
              const SizedBox(height: 3),
            if (caption.isNotEmpty)
              _FocusRevealSubtitle(
                text: caption,
                elapsedMsListenable: elapsedMsListenable,
                reduceMotion: reduceMotion,
                style: mainStyle,
                maxLines: 2,
              ),
          ],
        ),
      ),
    );
  }
}

/// 逐字柔焦显影字幕（局部监听时钟，前 1.1s 依次从香槟虚影聚焦成雾白衬线字）。
class _FocusRevealSubtitle extends StatelessWidget {
  const _FocusRevealSubtitle({
    required this.text,
    required this.elapsedMsListenable,
    required this.reduceMotion,
    this.textAlign = TextAlign.center,
    this.style,
    this.maxLines = 2,
  });

  final String text;
  final ValueListenable<int> elapsedMsListenable;
  final bool reduceMotion;
  final TextAlign textAlign;
  final TextStyle? style;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final baseStyle =
        style ??
        AppTheme.captionLightStyle.copyWith(
          fontSize: 15.5,
          letterSpacing: 1.0,
          shadows: const <Shadow>[
            Shadow(
              color: Color(0x99000000),
              blurRadius: 6,
              offset: Offset(0, 1),
            ),
          ],
        );

    if (reduceMotion) {
      return Text(
        text,
        textAlign: textAlign,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: baseStyle,
      );
    }

    final chars = text.characters.toList(growable: false);
    final totalChars = math.max(1, chars.length);
    final Widget settledText = Text(
      text,
      textAlign: textAlign,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: baseStyle,
    );

    final List<Shadow>? settledShadows = baseStyle.shadows;

    return RepaintBoundary(
      child: ValueListenableBuilder<int>(
        valueListenable: elapsedMsListenable,
        child: settledText,
        builder: (context, elapsedMs, child) {
          if (elapsedMs >= 1100) {
            return child!;
          }
          final progress = (elapsedMs / 1100.0).clamp(0.0, 1.0);
          final overallEase = Curves.easeOutCubic.transform(
            (progress / 0.65).clamp(0.0, 1.0),
          );
          final Color baseColor = baseStyle.color ?? AppTheme.viewerFg;
          return Transform.translate(
            offset: Offset(0.0, (1.0 - overallEase) * 3.0),
            child: Text.rich(
              TextSpan(
                children: <InlineSpan>[
                  for (int i = 0; i < chars.length; i++)
                    () {
                      final start = (i / totalChars) * 0.72;
                      final localT = ((progress - start) / 0.28).clamp(
                        0.0,
                        1.0,
                      );
                      final ease = Curves.easeOutCubic.transform(localT);
                      return TextSpan(
                        text: chars[i],
                        style: baseStyle.copyWith(
                          color: baseColor.withValues(alpha: ease),
                          shadows: ease >= 0.45
                              ? settledShadows
                              : const <Shadow>[],
                        ),
                      );
                    }(),
                ],
              ),
              textAlign: textAlign,
              maxLines: maxLines,
              overflow: TextOverflow.ellipsis,
            ),
          );
        },
      ),
    );
  }
}

/// 复古拍立得桌面剧场 + 收尾回忆照片墙（V11.2 全尺寸横屏防护 + 宽相纸 + 5 张历史衰减）：
/// - 动态按剩余视口高限高，横照自动切 Instax Wide 宽相纸；
/// - 历史散落卡最多保留 5 张阶梯透明衰减告别黑坨；
/// - 收尾拼墙按剩余高度动态反推格宽，矮横屏自动改单行横向胶片卷轴防溢出。
class _PolaroidTheaterStage extends StatelessWidget {
  const _PolaroidTheaterStage({
    required this.photos,
    required this.currentIndex,
    required this.stageElapsedMsListenable,
    required this.motionStateListenable,
    required this.isEnding,
    required this.paused,
    required this.reduceMotion,
    required this.logicalWidth,
    required this.devicePixelRatio,
    required this.safeTop,
    required this.safeBottom,
    this.safeLeft = 0.0,
    this.safeRight = 0.0,
    required this.replayEpoch,
  });

  final List<PhotoItem> photos;
  final int currentIndex;
  final ValueListenable<int> stageElapsedMsListenable;
  final ValueListenable<_TheaterMotionState> motionStateListenable;
  final bool isEnding;
  final bool paused;
  final bool reduceMotion;
  final double logicalWidth;
  final double devicePixelRatio;
  final double safeTop;
  final double safeBottom;
  final double safeLeft;
  final double safeRight;
  final int replayEpoch;

  static const List<double> _angles = <double>[
    -0.070,
    0.050,
    -0.042,
    0.062,
    -0.054,
    0.044,
    -0.058,
    0.052,
    -0.034,
  ];

  static const List<Offset> _scatterOffsets = <Offset>[
    Offset(-34, -36),
    Offset(32, -26),
    Offset(-24, 18),
    Offset(36, 22),
    Offset(-38, -10),
    Offset(26, -40),
    Offset(-22, 32),
    Offset(34, 10),
    Offset(0, 0),
  ];

  /// 按照片真实比例返回相纸卡片高宽比（`height / width`），横照走 Instax Wide 宽相纸。
  double _paperHeightToWidthRatio(PhotoItem photo) {
    final double photoAspect = PhotoZoomRoute.resolvePhotoAspect(
      photo,
    ).clamp(0.55, 1.85);
    if (photo.isLandscape || photoAspect >= 1.15) {
      // 宽相纸：宽大于高
      return 0.88;
    }
    if (photoAspect >= 0.92) {
      // 方形相纸
      return 1.10;
    }
    // 经典竖幅拍立得
    return 1.24;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final double w = math.max(160.0, constraints.maxWidth);
        final double h = math.max(160.0, constraints.maxHeight);
        final spec = AppWindowSpec.fromConstraints(constraints);
        final bool isTablet = spec.isTabletDevice && !spec.isPhoneLayout;
        final bool isTabletLandscape = spec.useLeftNavRail;
        final bool isCompactH = spec.isCompactHeight;
        final double safeHWidth = math.max(120.0, w - safeLeft - safeRight);
        final double stageCenterX = safeLeft + safeHWidth * 0.5;
        final double availH = math.max(120.0, h - safeTop - safeBottom);
        final double stageCenterY = safeTop + availH * 0.5;
        final double playCardHUpper = isTablet ? 470.0 : 410.0;
        final double playCardHLower = math.min(132.0, math.max(72.0, availH * 0.88));
        final double maxPlayCardH = (availH * 0.88).clamp(
          playCardHLower,
          math.max(playCardHLower, playCardHUpper),
        );
        final double playCardWUpper = isTablet ? 500.0 : 360.0;
        final double playCardWLower = math.min(
          160.0,
          math.max(84.0, safeHWidth - (isTablet ? 96.0 : 40.0)),
        );
        final double maxPlayCardW = (safeHWidth - (isTablet ? 96.0 : 40.0)).clamp(
          playCardWLower,
          math.max(playCardWLower, playCardWUpper),
        );
        final double scatterFactor = isCompactH
            ? 0.65
            : (isTabletLandscape ? 1.45 : (isTablet ? 1.20 : 0.92));

        // 播放态最多保留当前帧 + 3 张历史散落卡，保持层次且降低 GPU 离屏带宽
        final int startIndex;
        final int endExclusive;
        final bool singleRowEndingReel = isEnding && isCompactH;

        if (isEnding) {
          startIndex = 0;
          final int maxWallPhotos = singleRowEndingReel
              ? 5
              : (isTabletLandscape ? 12 : 9);
          endExclusive = math.min(photos.length, maxWallPhotos);
        } else {
          startIndex = math.max(0, currentIndex - 3);
          endExclusive = (currentIndex + 1).clamp(0, photos.length);
        }

        final int visibleCount = math.max(0, endExclusive - startIndex);

        // 收尾拼墙几何参数（按剩余高与左右安全区严格反推格宽，绝不溢屏或撞挖孔）
        final double gridGap = isCompactH
            ? 10.0
            : (isTabletLandscape ? 14.0 : (isTablet ? 12.0 : 10.0));
        final int gridCols = singleRowEndingReel
            ? math.max(1, visibleCount)
            : (isTabletLandscape ? 4 : 3);
        final int gridMaxRows = singleRowEndingReel ? 1 : 3;
        final int effectiveCols = math.min(
          gridCols,
          math.max(1, visibleCount),
        );
        final int effectiveRows = singleRowEndingReel
            ? 1
            : math.min(
                gridMaxRows,
                (visibleCount / math.max(1, effectiveCols)).ceil().clamp(
                  1,
                  gridMaxRows,
                ),
              );
        final double wallAvailH = math.max(96.0, availH - 12.0);
        final double wallLeftPad = (isTablet ? 48.0 : 20.0) + safeLeft;
        final double wallRightPad = (isTablet ? 48.0 : 20.0) + safeRight;
        final double wallAvailW = math.max(80.0, w - wallLeftPad - wallRightPad);
        final double maxCellWByW =
            (wallAvailW - gridGap * (effectiveCols - 1)) /
            math.max(1, effectiveCols);
        final double maxCellHByH =
            (wallAvailH - gridGap * (effectiveRows - 1)) /
            math.max(1, effectiveRows);
        const double wallAspectHToW = 1.16;
        final double rawGridCellW = math.min(
          maxCellWByW,
          maxCellHByH / wallAspectHToW,
        );
        final double maxGridCellW = isTablet ? 184.0 : 132.0;
        final double minGridCellW = math.min(
          56.0,
          math.max(36.0, rawGridCellW),
        );
        final double gridCellW = rawGridCellW.clamp(
          minGridCellW,
          math.max(minGridCellW, maxGridCellW),
        );
        final double gridCellH = gridCellW * wallAspectHToW;
        final double totalGridW =
            gridCellW * effectiveCols + gridGap * (effectiveCols - 1);
        final double totalGridH =
            gridCellH * effectiveRows + gridGap * (effectiveRows - 1);
        final double gridStartX = wallLeftPad + (wallAvailW - totalGridW) * 0.5;
        final double minGridY = safeTop;
        final double maxGridY = math.max(minGridY, h - safeBottom - totalGridH);
        final double gridStartY = (safeTop + (wallAvailH - totalGridH) * 0.5)
            .clamp(minGridY, maxGridY);

        return Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            for (int i = startIndex; i < endExclusive; i++)
              () {
                final photo = photos[i];
                final bool isCurrent = !isEnding && i == currentIndex;
                final double baseAngle = _angles[i % _angles.length];

                double targetLeft;
                double targetTop;
                double targetW;
                double targetH;
                double targetScale;
                double targetOpacity;
                double targetAngle = baseAngle;

                if (isEnding) {
                  final int localIdx = i - startIndex;
                  final int col = localIdx % effectiveCols;
                  final int row = localIdx ~/ effectiveCols;
                  targetW = gridCellW;
                  targetH = gridCellH;
                  targetLeft = gridStartX + col * (gridCellW + gridGap);
                  targetTop = gridStartY + row * (gridCellH + gridGap);
                  targetScale = 1.0;
                  // 收尾拼墙用 1.0 满不透明度释放离屏透明层（GPU 零 saveLayer）
                  targetOpacity = 1.0;
                  targetAngle = baseAngle * (singleRowEndingReel ? 0.55 : 0.72);
                } else {
                  final double hToW = _paperHeightToWidthRatio(photo);
                  double cardH = maxPlayCardH;
                  double cardW = cardH / hToW;
                  if (cardW > maxPlayCardW) {
                    cardW = maxPlayCardW;
                    cardH = cardW * hToW;
                  }
                  if (isCurrent) {
                    targetW = cardW;
                    targetH = cardH;
                    targetLeft = stageCenterX - cardW * 0.5;
                    targetTop = stageCenterY - cardH * 0.5;
                    targetScale = 1.0;
                    targetOpacity = 1.0;
                  } else {
                    final int depth = (currentIndex - i).clamp(1, 3);
                    final scatter = _scatterOffsets[i % _scatterOffsets.length];
                    targetW = cardW;
                    targetH = cardH;
                    final double minScatterLeft = safeLeft + 8.0;
                    final double maxScatterLeft = math.max(
                      minScatterLeft,
                      w - safeRight - cardW - 8.0,
                    );
                    targetLeft =
                        (stageCenterX - cardW * 0.5 + scatter.dx * scatterFactor)
                            .clamp(minScatterLeft, maxScatterLeft);
                    targetTop =
                        stageCenterY -
                        cardH * 0.5 +
                        scatter.dy * scatterFactor;
                    targetScale = (0.86 - (depth - 1) * 0.04).clamp(0.74, 0.86);
                    // 阶梯透明衰减 0.50 -> 0.22（最多 3 张历史卡），保持层次且降低 GPU 离屏带宽
                    targetOpacity = (0.50 - (depth - 1) * 0.14).clamp(
                      0.22,
                      0.50,
                    );
                  }
                }

                final bool allowAnimatedImage =
                    isCurrent &&
                    !paused &&
                    !reduceMotion &&
                    photo.isAnimatedImage;

                final ImageProvider provider = allowAnimatedImage
                    ? PhotoImageProviders.forTier(
                        photo.assetPath,
                        tier: PhotoDecodeTier.polaroidStage,
                        logicalScreenWidth: logicalWidth,
                        devicePixelRatio: devicePixelRatio,
                      )
                    : PhotoImageProviders.stillForTier(
                        photo.assetPath,
                        tier: PhotoDecodeTier.polaroidStage,
                        logicalScreenWidth: logicalWidth,
                        devicePixelRatio: devicePixelRatio,
                        isAnimated: photo.isAnimatedImage,
                        sha256: photo.sha256,
                      );

                final Widget paperCard = RepaintBoundary(
                  child: _PolaroidPaperCard(
                    photo: photo,
                    photoIndex: i,
                    compact: isEnding || targetH < 185.0,
                    provider: provider,
                    motionStateListenable:
                        (isCurrent &&
                            photo.isLivePhoto &&
                            photo.hasLocalMotionVideo &&
                            !reduceMotion)
                        ? motionStateListenable
                        : null,
                    reduceMotion: reduceMotion,
                  ),
                );

                Widget cardVisual = Transform.rotate(
                  angle: targetAngle,
                  child: paperCard,
                );

                if (isCurrent && !reduceMotion) {
                  cardVisual = ValueListenableBuilder<int>(
                    valueListenable: stageElapsedMsListenable,
                    child: cardVisual,
                    builder: (context, elapsedMs, child) {
                      if (elapsedMs >= 520) {
                        return child!;
                      }
                      final double flyT = Curves.easeOutBack.transform(
                        (elapsedMs / 520.0).clamp(0.0, 1.0),
                      );
                      final double arcDy = (1.0 - flyT) * (h * 0.36);
                      final double flyScale = 1.0 + (1.0 - flyT) * 0.07;
                      return Transform.translate(
                        offset: Offset(0.0, arcDy),
                        child: Transform.scale(scale: flyScale, child: child),
                      );
                    },
                  );
                } else {
                  cardVisual = Transform.scale(
                    scale: targetScale,
                    child: cardVisual,
                  );
                }

                return AnimatedPositioned(
                  key: ValueKey<String>('polaroid_${photo.id}_$replayEpoch'),
                  duration: reduceMotion
                      ? Duration.zero
                      : Duration(
                          milliseconds: isEnding ? 720 : (isCurrent ? 90 : 480),
                        ),
                  curve: isEnding ? Curves.easeOutCubic : Curves.easeOut,
                  left: targetLeft,
                  top: targetTop,
                  width: targetW,
                  height: targetH,
                  child: _PolaroidFadeLayer(
                    opacity: targetOpacity,
                    duration: reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 380),
                    child: cardVisual,
                  ),
                );
              }(),
          ],
        );
      },
    );
  }
}

/// 纯 GPU `FadeTransition` 透明度过渡层：
/// 满不透明且静止时直出 `child` 零 `OpacityLayer`，历史卡配合内部 `RepaintBoundary`
/// 走硬件合成器 alpha 混叠，避免 `AnimatedOpacity` 引发高频离屏重绘 `saveLayer`。
class _PolaroidFadeLayer extends StatefulWidget {
  const _PolaroidFadeLayer({
    required this.opacity,
    required this.duration,
    required this.child,
  });

  final double opacity;
  final Duration duration;
  final Widget child;

  @override
  State<_PolaroidFadeLayer> createState() => _PolaroidFadeLayerState();
}

class _PolaroidFadeLayerState extends State<_PolaroidFadeLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      value: widget.opacity.clamp(0.0, 1.0),
      duration: widget.duration,
    );
  }

  @override
  void didUpdateWidget(covariant _PolaroidFadeLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final double target = widget.opacity.clamp(0.0, 1.0);
    if (widget.duration != oldWidget.duration) {
      _controller.duration = widget.duration;
    }
    if ((target - _controller.value).abs() > 0.001) {
      if (widget.duration == Duration.zero) {
        _controller.value = target;
      } else {
        unawaited(
          _controller.animateTo(
            target,
            duration: widget.duration,
            curve: Curves.easeOut,
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _controller,
      child: widget.child,
    );
  }
}

class _PolaroidPaperCard extends StatelessWidget {
  const _PolaroidPaperCard({
    required this.photo,
    required this.photoIndex,
    required this.compact,
    required this.provider,
    required this.reduceMotion,
    this.motionStateListenable,
  });

  final PhotoItem photo;
  final int photoIndex;
  final bool compact;
  final ImageProvider provider;
  final bool reduceMotion;
  final ValueListenable<_TheaterMotionState>? motionStateListenable;

  @override
  Widget build(BuildContext context) {
    final double sidePad = compact ? 5.0 : 12.0;
    final double bottomPad = compact ? 10.0 : 11.0;
    final String primaryLine = <String>[
      photo.timeLabel.trim(),
      photo.caption.trim(),
    ].where((s) => s.isNotEmpty).join(' · ');
    final String secondaryLine = <String>[
      photo.location.trim(),
      FilmExifHelper.tagFor(photo).trim(),
    ].where((s) => s.isNotEmpty).join(' · ');

    return Container(
      padding: EdgeInsets.fromLTRB(sidePad, sidePad, sidePad, bottomPad),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F2EA),
        borderRadius: BorderRadius.circular(compact ? 4 : 7),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: compact ? 0.36 : 0.48),
            blurRadius: compact ? 14 : 26,
            offset: Offset(0, compact ? 6 : 14),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2.5),
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  Image(
                    image: provider,
                    fit: BoxFit.cover,
                    alignment: photo.smartAlignment,
                    gaplessPlayback: true,
                  ),
                  if (motionStateListenable != null)
                    ValueListenableBuilder<_TheaterMotionState>(
                      valueListenable: motionStateListenable!,
                      builder: (context, motion, _) {
                        if (!motion.mountTexture ||
                            motion.textureId == null ||
                            motion.photoId != photo.id ||
                            motion.photoIndex != photoIndex) {
                          return const SizedBox.shrink();
                        }
                        final double aspect =
                            motion.videoAspectRatio ??
                            PhotoZoomRoute.resolvePhotoAspect(photo);
                        return Positioned.fill(
                          child: _TheaterTextureFadeOverlay(
                            key: ValueKey<int>(motion.textureId!),
                            textureId: motion.textureId!,
                            aspectRatio: aspect,
                            fit: BoxFit.cover,
                            visible: motion.isPlaying && motion.hasFirstFrame,
                            reduceMotion: reduceMotion,
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
          if (!compact) ...<Widget>[
            const SizedBox(height: 9),
            MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.12,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    if (primaryLine.isNotEmpty)
                      Text(
                        primaryLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.chapterQuoteStyle.copyWith(
                          fontSize: 12.8,
                          height: 1.25,
                          color: AppTheme.textInkDark,
                        ),
                      ),
                    if (secondaryLine.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 2),
                      Text(
                        secondaryLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.monoMetaStyle(
                          fontSize: 10.2,
                          height: 1.2,
                          color: AppTheme.textInkMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _IntroOverlay extends StatelessWidget {
  const _IntroOverlay({
    required this.album,
    required this.elapsedMsListenable,
    required this.totalMs,
    required this.reduceMotion,
  });

  final AlbumModel album;
  final ValueListenable<int> elapsedMsListenable;
  final int totalMs;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.sizeOf(context).width;
    final double titleFontSize = screenW <= 340 ? 28.0 : 36.0;
    final Widget content = SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.2,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  album.date,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: AppTheme.eyebrowStyle.copyWith(
                    fontSize: 13,
                    letterSpacing: 3.0,
                    color: _kTheaterWarmGold,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  album.title,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: AppTheme.albumTitleStyle.copyWith(
                    fontSize: titleFontSize,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  album.subtitle,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: AppTheme.chapterQuoteStyle.copyWith(
                    fontSize: 14.5,
                    color: AppTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (reduceMotion) {
      return content;
    }

    return FadeTransition(
      opacity: _ListenableOpacityAnimation(elapsedMsListenable, (elapsedMs) {
        final t = (elapsedMs / totalMs).clamp(0.0, 1.0);
        return Curves.easeOut.transform((t / 0.45).clamp(0.0, 1.0));
      }),
      child: content,
    );
  }
}

class _EndingOverlay extends StatefulWidget {
  const _EndingOverlay({
    required this.album,
    required this.totalHearts,
    required this.onReplay,
    required this.onClose,
    required this.reduceMotion,
  });

  final AlbumModel album;
  final int totalHearts;
  final VoidCallback onReplay;
  final VoidCallback onClose;
  final bool reduceMotion;

  @override
  State<_EndingOverlay> createState() => _EndingOverlayState();
}

class _EndingOverlayState extends State<_EndingOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fadeCtrl;
  late final Animation<double> _opacity;

  @override
  void initState() {
    super.initState();
    _fadeCtrl = AnimationController(
      vsync: this,
      duration: widget.reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 620),
      value: widget.reduceMotion ? 1.0 : 0.0,
    );
    _opacity = _fadeCtrl.drive(CurveTween(curve: Curves.easeOutCubic));
    if (!widget.reduceMotion) {
      unawaited(_fadeCtrl.forward());
    }
  }

  @override
  void dispose() {
    _fadeCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final album = widget.album;
    final totalHearts = widget.totalHearts;
    final onReplay = widget.onReplay;
    final onClose = widget.onClose;
    return Positioned.fill(
      child: FadeTransition(
        opacity: _opacity,
        child: ColoredBox(
          color: AppTheme.obsidianDeep.withValues(alpha: 0.56),
          child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              child: MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.2,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '✦  ${album.coupleLabel}  ·  心动 $totalHearts',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: AppTheme.eyebrowStyle.copyWith(
                        fontSize: 11.5,
                        letterSpacing: 2.0,
                        color: _kTheaterWarmGold,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      album.closingLine,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: AppTheme.albumTitleStyle.copyWith(
                        fontSize: 24,
                        height: 1.38,
                      ),
                    ),
                    const SizedBox(height: 24),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 14,
                      runSpacing: 10,
                      children: <Widget>[
                        Semantics(
                          button: true,
                          excludeSemantics: true,
                          label: '重播回忆',
                          child: SpringPressable(
                            onTap: onReplay,
                            borderRadius: 999,
                            rippleColor: _kTheaterWarmGold,
                            hapticCue: 'glass_switch',
                            playGlassSound: true,
                            child: Container(
                              constraints: const BoxConstraints(
                                minHeight: 44.0,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 26,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: const Color(0xFFF2EEE8),
                                boxShadow: const <BoxShadow>[
                                  BoxShadow(
                                    color: Color(0x40080706),
                                    blurRadius: 18,
                                    offset: Offset(0, 6),
                                  ),
                                ],
                              ),
                              alignment: Alignment.center,
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Icon(
                                    Icons.replay_rounded,
                                    size: 18,
                                    color: Color(0xFF181614),
                                  ),
                                  SizedBox(width: 8),
                                  Text(
                                    '重播',
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFF181614),
                                      letterSpacing: 1.2,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        Semantics(
                          button: true,
                          excludeSemantics: true,
                          label: '返回画册',
                          child: SpringPressable(
                            onTap: onClose,
                            borderRadius: 999,
                            rippleColor: _kTheaterWarmGold,
                            hapticCue: 'light_tap',
                            child: Container(
                              constraints: const BoxConstraints(
                                minHeight: 44.0,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 22,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: Colors.white.withValues(alpha: 0.08),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.22),
                                  width: 0.75,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: const Text(
                                '返回画册',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                  color: AppTheme.viewerFg,
                                  letterSpacing: 1.0,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        ),
      ),
    );
  }
}

class _WarmLightLeakTransition extends StatelessWidget {
  const _WarmLightLeakTransition({
    required this.stylePreset,
    required this.fadeElapsedMsListenable,
    required this.crossFadeMs,
  });

  final MemoryStylePreset stylePreset;
  final ValueListenable<int> fadeElapsedMsListenable;
  final int crossFadeMs;

  @override
  Widget build(BuildContext context) {
    final Color tint = stylePreset == MemoryStylePreset.warmFilm
        ? _kTheaterWarmGold
        : AppTheme.accentRoseGlow;

    return ValueListenableBuilder<int>(
      valueListenable: fadeElapsedMsListenable,
      builder: (context, fadeMs, _) {
        final double fadeProgress = (fadeMs / crossFadeMs).clamp(0.0, 1.0);
        final peak = math.sin(fadeProgress * math.pi).clamp(0.0, 1.0);
        if (peak <= 0.02) {
          return const SizedBox.shrink();
        }
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: const Alignment(-0.9, -0.7),
              end: const Alignment(0.8, 0.8),
              colors: <Color>[
                tint.withValues(alpha: peak * 0.22),
                Colors.transparent,
              ],
            ),
          ),
        );
      },
    );
  }
}

class _BokehParticlesLayer extends StatefulWidget {
  const _BokehParticlesLayer({
    required this.paused,
    required this.tintColor,
    this.richMode = false,
  });

  final bool paused;
  final Color tintColor;
  final bool richMode;

  @override
  State<_BokehParticlesLayer> createState() => _BokehParticlesLayerState();
}

class _BokehParticlesLayerState extends State<_BokehParticlesLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 12),
    );
    if (!widget.paused) {
      _controller.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant _BokehParticlesLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.paused != oldWidget.paused) {
      if (widget.paused) {
        _controller.stop();
      } else {
        _controller.repeat();
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        painter: _BokehPainter(
          animation: _controller,
          tint: widget.tintColor,
          richMode: widget.richMode,
        ),
      ),
    );
  }
}

/// 将高频毫秒 `ValueListenable<int>` 零开销适配为 `Animation<double>`，
/// 供 `FadeTransition` 直接走 GPU 合成层透明度，避免逐帧 `Opacity` 触发离屏 `saveLayer`。
class _ListenableOpacityAnimation extends Animation<double> {
  _ListenableOpacityAnimation(this._source, this._mapper);

  final ValueListenable<int> _source;
  final double Function(int value) _mapper;

  @override
  void addListener(VoidCallback listener) => _source.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _source.removeListener(listener);

  @override
  void addStatusListener(AnimationStatusListener listener) {}

  @override
  void removeStatusListener(AnimationStatusListener listener) {}

  @override
  AnimationStatus get status => AnimationStatus.forward;

  @override
  double get value => _mapper(_source.value).clamp(0.0, 1.0);
}

class _BokehPainter extends CustomPainter {
  _BokehPainter({
    required this.animation,
    required this.tint,
    required this.richMode,
  }) : super(repaint: animation);

  final Animation<double> animation;
  final Color tint;
  final bool richMode;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    final double progress = animation.value;
    final paint = Paint()..blendMode = BlendMode.plus;
    final int count = richMode ? 12 : 7;
    for (int i = 0; i < count; i++) {
      final phase = (progress + i * (richMode ? 0.095 : 0.13)) % 1.0;
      final x =
          size.width * ((0.10 + (i % 8) * 0.11 + math.sin(phase * 6.28) * 0.05));
      final y = size.height * (1.05 - phase * 1.15);
      final r = (richMode ? 24.0 : 18.0) + (i % 3) * (richMode ? 18.0 : 14.0);
      final alpha = math.sin(phase * math.pi) * (richMode ? 0.17 : 0.10);
      final Color dotTint = richMode && i.isOdd ? AppTheme.accentRoseGlow : tint;
      paint.shader = RadialGradient(
        colors: <Color>[dotTint.withValues(alpha: alpha), Colors.transparent],
      ).createShader(Rect.fromCircle(center: Offset(x, y), radius: r));
      canvas.drawCircle(Offset(x, y), r, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _BokehPainter oldDelegate) {
    return oldDelegate.animation != animation ||
        oldDelegate.tint != tint ||
        oldDelegate.richMode != richMode;
  }
}
