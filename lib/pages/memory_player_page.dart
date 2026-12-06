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
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/glass_toast.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/photo_zoom_route.dart';
import '../widgets/silk_shader_canvas.dart';
import '../widgets/spring_pressable.dart';
import 'viewer/viewer_display_controller.dart';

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

  late final int _ambientSessionToken;
  late final int _wakelockToken;
  late final int _motionOwnerToken;
  late final bool _wasMutedBeforeTheater;
  late final Animation<double> _fadeOutOpacity = _ListenableOpacityAnimation(
    _fadeElapsedMs,
    (fadeMs) => 1.0 - Curves.easeInOut.transform((fadeMs / _crossFadeMs).clamp(0.0, 1.0)),
  );
  late final Animation<double> _fadeInOpacity = _ListenableOpacityAnimation(
    _fadeElapsedMs,
    (fadeMs) => Curves.easeInOut.transform((fadeMs / _crossFadeMs).clamp(0.0, 1.0)),
  );

  @override
  void initState() {
    super.initState();
    _ambientSessionToken = SoundService.instance.acquireAmbientSession();
    _wakelockToken = WakelockService.acquireSession();
    _motionOwnerToken = MotionPlayerService.instance.acquireOwnerToken();
    _wasMutedBeforeTheater = SoundService.instance.isMuted.value;
    WidgetsBinding.instance.addObserver(this);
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
    unawaited(WakelockService.enable(sessionToken: _wakelockToken));
    unawaited(ViewerDisplayController.acquireHdrColorMode());
    unawaited(ViewerDisplayController.acquireLandscapeSupport());
    _orientationLock = ViewerDisplayController.orientationLockMode;
    unawaited(
      SoundService.instance.startAmbient(
        customAudioPath: _effectiveBgmPath,
        sessionToken: _ambientSessionToken,
      ),
    );
    _enterImmersiveMode();

    _revealController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
    _ticker = createTicker(_onTick)..start();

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
    SoundService.instance.audioFocusLostNotifier.removeListener(
      _onAudioFocusLostChanged,
    );
    SoundService.instance.customBgmFallbackTickNotifier.removeListener(
      _onCustomBgmFallback,
    );
    WidgetsBinding.instance.removeObserver(this);
    final isAmbientOwner =
        SoundService.instance.isAmbientSessionActive(_ambientSessionToken);
    unawaited(
      MotionPlayerService.instance.disposeTexture(
        _motionState.value.textureId,
        _motionOwnerToken,
      ),
    );
    TiltSensorService.instance.detach();
    _ticker.dispose();
    _revealController.dispose();
    _stageElapsedMs.dispose();
    _fadeElapsedMs.dispose();
    _motionState.dispose();
    GlassToast.dismiss();
    if (isAmbientOwner &&
        !_wasMutedBeforeTheater &&
        SoundService.instance.isMuted.value) {
      unawaited(SoundService.instance.setMuted(false));
    }
    unawaited(
      SoundService.instance.stopAmbient(sessionToken: _ambientSessionToken),
    );
    unawaited(WakelockService.disable(sessionToken: _wakelockToken));
    unawaited(ViewerDisplayController.releaseLandscapeSupport());
    unawaited(ViewerDisplayController.releaseHdrColorMode());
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
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(SoundService.instance.pauseAmbient());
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
    } else if (state == AppLifecycleState.resumed) {
      // 回到前台时若由后台暂停，保持暂停态并展示舞台中央「轻触继续」胶囊，等待用户轻触恢复
      if (_backgroundPaused && _stage != _PlaybackStage.ending) {
        _lastTickElapsed = null;
      }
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
    if (store == null || !_canManageBgm) return;
    V3HapticsBridge.trigger('light_tap');
    _hudHideTimer?.cancel();
    bool picking = false;

    final cinemaSheetTheme = AdaptivePhotoTheme.fromGalleryTheme(
      themeId: GalleryThemeId.eveningCinema,
    );

    await showGalleryModalSheet<void>(
      context: context,
      theme: cinemaSheetTheme,
      sheetKey: const Key('theater_bgm_sheet'),
      maxHeightFactor: 0.68,
      contentPadding: const EdgeInsets.fromLTRB(20, 2, 20, 18),
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            return ListenableBuilder(
              listenable: store,
              builder: (sheetCtx, _) {
                final latest = store.albumById(widget.album.albumId);
                final bool hasCustom = latest?.hasCustomBgm == true;
                final String currentTitle = hasCustom
                    ? ((latest!.bgmTitle != null &&
                              latest.bgmTitle!.trim().isNotEmpty)
                          ? latest.bgmTitle!.trim()
                          : '自定义配乐')
                    : '默认 · 海浪轻语';

                return SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Row(
                              children: <Widget>[
                                Icon(
                                  Icons.music_note_rounded,
                                  size: 20,
                                  color: theme.accent,
                                ),
                                const SizedBox(width: 8),
                                const Expanded(
                                  child: Text(
                                    '剧场配乐',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w500,
                                      color: AppTheme.textPrimary,
                                      letterSpacing: 0.6,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  onPressed: () =>
                                      Navigator.of(sheetCtx).pop(),
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    size: 20,
                                    color: AppTheme.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 12,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(16),
                                color: Colors.white.withValues(alpha: 0.06),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.10),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  const Text(
                                    '当前正在使用',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: AppTheme.textSecondary,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    currentTitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w500,
                                      color: AppTheme.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    hasCustom
                                        ? '相册专属本地音乐 · 柔和 0.32x 平衡响度'
                                        : '内置轻柔海浪白噪音 · 不打断回忆叙事',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      color: AppTheme.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 14),
                            SpringPressable(
                              key: const Key('theater_bgm_pick_btn'),
                              onTap: picking
                                  ? null
                                  : () async {
                                      final bool wasManualPausedBeforePick =
                                          _userPaused && !_backgroundPaused;
                                      setSheetState(() => picking = true);
                                      try {
                                        final res = await MediaImportService
                                            .instance
                                            .pickAudio();
                                        final String? newPath =
                                            res.path?.trim();
                                        if (!mounted) {
                                          if (res.status ==
                                                  AudioPickStatus.success &&
                                              newPath != null &&
                                              newPath.isNotEmpty &&
                                              !store.containsMediaPath(
                                                newPath,
                                              )) {
                                            unawaited(
                                              MediaImportService.instance
                                                  .deleteLocalFile(newPath),
                                            );
                                          }
                                          return;
                                        }
                                        if (res.status ==
                                            AudioPickStatus.cancelled) {
                                          return;
                                        }
                                        if (res.status !=
                                                AudioPickStatus.success ||
                                            newPath == null ||
                                            newPath.isEmpty) {
                                          GlassToast.show(
                                            context,
                                            DiagnosticLogService
                                                .describeStructuredError(
                                              res.errorCode,
                                            ),
                                            theme: theme,
                                            icon: Icons.music_off_rounded,
                                          );
                                          return;
                                        }
                                        if (store.albumById(
                                              widget.album.albumId,
                                            ) ==
                                            null) {
                                          if (!store.containsMediaPath(
                                            newPath,
                                          )) {
                                            unawaited(
                                              MediaImportService.instance
                                                  .deleteLocalFile(newPath),
                                            );
                                          }
                                          if (sheetCtx.mounted) {
                                            Navigator.of(sheetCtx).pop();
                                          }
                                          return;
                                        }
                                        final String newTitle =
                                            (res.title != null &&
                                                    res.title!
                                                        .trim()
                                                        .isNotEmpty)
                                                ? res.title!.trim()
                                                : '自定义配乐';
                                        store.updateAlbum(
                                          albumId: widget.album.albumId,
                                          bgmPath: newPath,
                                          bgmTitle: newTitle,
                                        );
                                        if (!wasManualPausedBeforePick &&
                                            _backgroundPaused &&
                                            _stage != _PlaybackStage.ending) {
                                          setState(() {
                                            _backgroundPaused = false;
                                            _userPaused = false;
                                            _holdPaused = false;
                                            _lastTickElapsed = null;
                                          });
                                          _syncActiveMotionForCurrentPhoto(
                                            allowRestartSamePhoto: true,
                                          );
                                        }
                                        if (!_isPaused &&
                                            _stage != _PlaybackStage.ending) {
                                          _pendingBgmSwitch = false;
                                          unawaited(
                                            SoundService.instance.switchAmbient(
                                              customAudioPath: newPath,
                                            ),
                                          );
                                        } else {
                                          _pendingBgmSwitch = true;
                                        }
                                        V3HapticsBridge.trigger('glass_switch');
                                        if (sheetCtx.mounted) {
                                          Navigator.of(sheetCtx).pop();
                                        }
                                        if (mounted) {
                                          GlassToast.show(
                                            context,
                                            '已切换剧场配乐：$newTitle',
                                            theme: theme,
                                            icon: Icons.music_note_rounded,
                                          );
                                        }
                                      } finally {
                                        if (sheetCtx.mounted) {
                                          setSheetState(() => picking = false);
                                        }
                                      }
                                    },
                              borderRadius: 999,
                              rippleColor: theme.accent,
                              hapticCue: 'light_tap',
                              child: Container(
                                height: 46,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: const Color(0xFFF5EFE8),
                                ),
                                alignment: Alignment.center,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    const Icon(
                                      Icons.library_music_outlined,
                                      size: 17,
                                      color: Color(0xFF161412),
                                    ),
                                    const SizedBox(width: 7),
                                    Flexible(
                                      child: Text(
                                        picking ? '挑选音乐中…' : '选择本地音乐',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600,
                                          color: Color(0xFF161412),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            if (hasCustom) ...<Widget>[
                              const SizedBox(height: 10),
                              SpringPressable(
                                key: const Key('theater_bgm_reset_btn'),
                                onTap: picking
                                    ? null
                                    : () {
                                        if (store.albumById(
                                              widget.album.albumId,
                                            ) ==
                                            null) {
                                          if (sheetCtx.mounted) {
                                            Navigator.of(sheetCtx).pop();
                                          }
                                          return;
                                        }
                                        store.updateAlbum(
                                          albumId: widget.album.albumId,
                                          clearBgm: true,
                                        );
                                        if (!_isPaused &&
                                            _stage != _PlaybackStage.ending) {
                                          _pendingBgmSwitch = false;
                                          unawaited(
                                            SoundService.instance.switchAmbient(
                                              customAudioPath: null,
                                            ),
                                          );
                                        } else {
                                          _pendingBgmSwitch = true;
                                        }
                                        V3HapticsBridge.trigger('light_tap');
                                        if (sheetCtx.mounted) {
                                          Navigator.of(sheetCtx).pop();
                                        }
                                        if (mounted) {
                                          GlassToast.show(
                                            context,
                                            '已恢复默认海浪氛围音',
                                            theme: theme,
                                            icon: Icons.waves_rounded,
                                          );
                                        }
                                      },
                                borderRadius: 999,
                                rippleColor: theme.accent,
                                hapticCue: 'light_tap',
                                child: Container(
                                  height: 44,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    color: Colors.white.withValues(alpha: 0.08),
                                    border: Border.all(
                                      color: Colors.white.withValues(
                                        alpha: 0.14,
                                      ),
                                    ),
                                  ),
                                  alignment: Alignment.center,
                                  child: const Text(
                                    '恢复默认海浪音',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      color: AppTheme.textPrimary,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                );
              },
            );
          },
        );
      },
    );

    if (mounted) {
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
    final epoch = ++_warmupEpoch;
    unawaited(
      PhotoWarmupService.warmupPolaroidTheater(
        context,
        widget.album,
        startingIndex: _currentIndex,
        tier: _stylePreset == MemoryStylePreset.polaroid
            ? PhotoDecodeTier.polaroidStage
            : PhotoDecodeTier.fullHero,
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
    if (_isPaused || _stage == _PlaybackStage.ending) {
      _lastTickElapsed = elapsed;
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
    _stopLivePhotoPlayback();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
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
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  '这本相册里还没有照片可以放映',
                  style: AppTheme.chapterQuoteStyle.copyWith(
                    color: AppTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 16),
                TextButton(
                  onPressed: _closePlayer,
                  child: const Text('返回相册'),
                ),
              ],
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
    final theme = AdaptivePhotoTheme.fromPhoto(ambientPhoto);
    final bool showHud = _stage == _PlaybackStage.intro ||
        _stage == _PlaybackStage.ending ||
        _isPaused ||
        _hudVisible;
    final bool showResumePrompt =
        _backgroundPaused && _isPaused && _stage != _PlaybackStage.ending;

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
          final origin = widget.originOffset ??
              Offset(media.size.width * 0.85, media.size.height * 0.55);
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
              }
            },
            onLongPressEnd: (_) {
              if (_holdPaused) {
                setState(() {
                  _holdPaused = false;
                  _lastTickElapsed = null;
                });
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
                _scheduleHudAutoHide(delayMs: 2000);
                _syncActiveMotionForCurrentPhoto(allowRestartSamePhoto: true);
              }
            },
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                // 1. 随图自适应 GPU 流光丝绸底布（内部自监听陀螺仪，零整页重建）
                SilkShaderCanvas(
                  theme: theme,
                  animate: !reduceMotion,
                  tiltListenable:
                      reduceMotion ? null : TiltSensorService.instance.tilt,
                  tyndallIntensity:
                      _stylePreset == MemoryStylePreset.warmFilm ? 0.72 : 0.45,
                ),

                // 2. 暖光/液态梦境浮动光斑氛围
                if (!reduceMotion &&
                    _stylePreset != MemoryStylePreset.polaroid)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: _BokehParticlesLayer(
                        paused: _isPaused || _stage == _PlaybackStage.ending,
                        tintColor: theme.accent,
                      ),
                    ),
                  ),

                // 3. 主剧场舞台：片头 / 宽银幕剧场 / 拍立得剧场与 3×3 拼墙收尾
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
                      logicalWidth: media.size.width,
                      devicePixelRatio: media.devicePixelRatio,
                      replayEpoch: _replayEpoch,
                    ),
                  )
                else
                  ..._buildWidescreenLayers(
                    media: media,
                    currentPhoto: currentPhoto,
                    outgoingPhoto: outgoingPhoto,
                    reduceMotion: reduceMotion,
                  ),

                // 2.35:1 电影上下遮幅黑边（仅宽银幕模式）
                if (_stage != _PlaybackStage.intro &&
                    _stylePreset != MemoryStylePreset.polaroid) ...<Widget>[
                  _LetterboxBar(
                    alignment: Alignment.topCenter,
                    height: _stage == _PlaybackStage.ending
                        ? media.size.height * 0.08
                        : media.size.height * 0.11,
                    reduceMotion: reduceMotion,
                  ),
                  _LetterboxBar(
                    alignment: Alignment.bottomCenter,
                    height: _stage == _PlaybackStage.ending
                        ? media.size.height * 0.08
                        : media.size.height * 0.11,
                    reduceMotion: reduceMotion,
                  ),
                ],

                // 左右边缘轻点切换上一张/下一张
                if (_stage == _PlaybackStage.playing) ...<Widget>[
                  Positioned(
                    left: 0,
                    top: 110,
                    bottom: 120,
                    width: 60,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () => _jumpRelative(-1),
                    ),
                  ),
                  Positioned(
                    right: 0,
                    top: 110,
                    bottom: 120,
                    width: 60,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () => _jumpRelative(1),
                    ),
                  ),
                ],

                // 4. 宽银幕逐字柔焦显影字幕（局部监听 _stageElapsedMs，零整页 rebuild，留足底部风格栏空间）
                if (_stage == _PlaybackStage.playing &&
                    _stylePreset != MemoryStylePreset.polaroid)
                  Positioned(
                    left: 24,
                    right: 24,
                    bottom: math.max(
                      media.size.height * 0.12 + 12,
                      media.padding.bottom + 66,
                    ),
                    child: IgnorePointer(
                      child: Center(
                        child: _FocusRevealSubtitle(
                          key: ValueKey<String>(
                            'sub_${currentPhoto.id}_$_replayEpoch',
                          ),
                          text:
                              '${currentPhoto.timeLabel} · ${currentPhoto.caption}',
                          elapsedMsListenable: _stageElapsedMs,
                          reduceMotion: reduceMotion,
                        ),
                      ),
                    ),
                  ),

                // 5. 收尾遮罩、总诗句与晶莹圆形重播按钮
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

                // 7. 顶部极细分段胶片进度条 + 精简自动隐栏控制条
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    ignoring: !showHud,
                    child: AnimatedOpacity(
                      opacity: showHud ? 1.0 : 0.0,
                      duration: Duration(milliseconds: reduceMotion ? 80 : 280),
                      child: SafeArea(
                        bottom: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(14, 6, 12, 8),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              if (_stage == _PlaybackStage.playing &&
                                  photos.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Row(
                                    children: <Widget>[
                                      for (int i = 0; i < photos.length; i++)
                                        Expanded(
                                          child: Container(
                                            height: 2.0,
                                            margin: EdgeInsets.only(
                                              right: i == photos.length - 1 ? 0 : 3,
                                            ),
                                            decoration: BoxDecoration(
                                              borderRadius: BorderRadius.circular(99),
                                              color: i <= _currentIndex
                                                  ? AppTheme.viewerFg.withValues(
                                                      alpha: i == _currentIndex
                                                          ? 0.92
                                                          : 0.56,
                                                    )
                                                  : Colors.white.withValues(
                                                      alpha: 0.18,
                                                    ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              Row(
                                children: <Widget>[
                                  Expanded(
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        alignment: Alignment.centerLeft,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 6,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(
                                              999,
                                            ),
                                            color: const Color(0xBA181513),
                                            border: Border.all(
                                              color: Colors.white.withValues(
                                                alpha: 0.14,
                                              ),
                                              width: 0.6,
                                            ),
                                          ),
                                          child: Text(
                                            '${(_currentIndex + 1).toString().padLeft(2, '0')} / ${photos.length.toString().padLeft(2, '0')}',
                                            maxLines: 1,
                                            softWrap: false,
                                            textScaler: MediaQuery.textScalerOf(
                                              context,
                                            ).clamp(maxScaleFactor: 1.15),
                                            style: ThemeTypography.monoMetaStyle(
                                              color: AppTheme.viewerFg,
                                              fontSize: 11.5,
                                              letterSpacing: 1.2,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  if (_canManageBgm) ...<Widget>[
                                    ListenableBuilder(
                                      listenable: widget.libraryStore!,
                                      builder: (context, _) {
                                        final bool hasCustom =
                                            _effectiveBgmPath != null;
                                        return _HudIconButton(
                                          key: const Key('theater_bgm_btn'),
                                          tooltip: '剧场配乐：$_effectiveBgmTitle',
                                          icon: hasCustom
                                              ? Icons.music_note_rounded
                                              : Icons.music_note_outlined,
                                          onPressed: () => _openBgmSheet(theme),
                                        );
                                      },
                                    ),
                                    const SizedBox(width: 4),
                                  ],
                                  ValueListenableBuilder<bool>(
                                    valueListenable: SoundService.instance.isMuted,
                                    builder: (context, muted, _) {
                                      return _HudIconButton(
                                        tooltip: muted ? '取消静音' : '静音',
                                        icon: muted
                                            ? Icons.volume_off_rounded
                                            : Icons.volume_up_rounded,
                                        onPressed: () {
                                          final bool willUnmute =
                                              SoundService.instance.isMuted.value;
                                          unawaited(
                                            SoundService.instance.toggleMute(),
                                          );
                                          if (willUnmute &&
                                              !_isPaused &&
                                              _stage != _PlaybackStage.ending) {
                                            if (_pendingBgmSwitch) {
                                              _pendingBgmSwitch = false;
                                              unawaited(
                                                SoundService.instance.switchAmbient(
                                                  customAudioPath:
                                                      _effectiveBgmPath,
                                                ),
                                              );
                                            } else {
                                              unawaited(
                                                SoundService.instance
                                                    .resumeAmbient(),
                                              );
                                            }
                                          }
                                          _wakeHud();
                                        },
                                      );
                                    },
                                  ),
                                  const SizedBox(width: 4),
                                  _HudIconButton(
                                    key: const Key('theater_orientation_lock_btn'),
                                    tooltip: _orientationLock.isLocked
                                        ? '${_orientationLock.label}（点按解锁）'
                                        : '锁定当前屏幕方向',
                                    icon: _orientationLock.isLocked
                                        ? Icons.screen_lock_rotation_rounded
                                        : Icons.screen_rotation_rounded,
                                    onPressed: () {
                                      V3HapticsBridge.trigger('light_tap');
                                      unawaited(_toggleOrientationLock());
                                    },
                                  ),
                                  const SizedBox(width: 4),
                                  if (_stage == _PlaybackStage.playing) ...<Widget>[
                                    _HudIconButton(
                                      tooltip: _isPaused ? '继续' : '暂停',
                                      icon: _isPaused
                                          ? Icons.play_arrow_rounded
                                          : Icons.pause_rounded,
                                      onPressed: _toggleUserPause,
                                    ),
                                    const SizedBox(width: 4),
                                  ],
                                  _HudIconButton(
                                    tooltip: '关闭回忆放映',
                                    icon: Icons.close_rounded,
                                    onPressed: _closePlayer,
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

                // 8. 底部安全区剧场风格切换悬浮胶囊（避免 320dp 顶栏横向挤压）
                if (_stage != _PlaybackStage.ending)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: media.padding.bottom + 14,
                    child: IgnorePointer(
                      ignoring: !showHud,
                      child: AnimatedOpacity(
                        opacity: showHud ? 1.0 : 0.0,
                        duration: Duration(milliseconds: reduceMotion ? 80 : 280),
                        child: Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: LiquidGlassContainer(
                              borderRadius: 999,
                              isDark: true,
                              blurSigma: 0,
                              enableBlur: false,
                              fillColor: const Color(0xCC181513),
                              padding: const EdgeInsets.all(4),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: MemoryStylePreset.values.map((preset) {
                                  final selected = _stylePreset == preset;
                                  return GestureDetector(
                                    onTap: () => _switchStyle(preset),
                                    child: AnimatedContainer(
                                      duration: reduceMotion
                                          ? Duration.zero
                                          : AppMotion.quickSwitch,
                                      curve: AppMotion.switchCurve,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(999),
                                        color: selected
                                            ? theme.accent.withValues(alpha: 0.78)
                                            : Colors.transparent,
                                      ),
                                      child: Text(
                                        preset.label,
                                        textScaler: MediaQuery.textScalerOf(
                                          context,
                                        ).clamp(maxScaleFactor: 1.2),
                                        style: ThemeTypography.metaStyle(
                                          fontSize: 11.8,
                                          fontWeight: selected
                                              ? FontWeight.w600
                                              : FontWeight.w400,
                                          color: selected
                                              ? theme.onAccent
                                              : AppTheme.textSecondary,
                                        ),
                                      ),
                                    ),
                                  );
                                }).toList(growable: false),
                              ),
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
                    top: media.padding.top + 64,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: LiquidGlassContainer(
                        borderRadius: 999,
                        isDark: true,
                        blurSigma: 0,
                        enableBlur: false,
                        fillColor: const Color(0xCC181513),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 6,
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
              ],
            ),
          ),
        ),
      ),
      ),
    );
  }

  List<Widget> _buildWidescreenLayers({
    required MediaQueryData media,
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
        isCurrentActive: false,
        paused: _isPaused,
        reduceMotion: reduceMotion,
        logicalWidth: media.size.width,
        devicePixelRatio: media.devicePixelRatio,
        motionStateListenable: _motionState,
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
      isCurrentActive: _stage == _PlaybackStage.playing,
      paused: _isPaused,
      reduceMotion: reduceMotion,
      logicalWidth: media.size.width,
      devicePixelRatio: media.devicePixelRatio,
      motionStateListenable: _motionState,
    );

    layers.add(
      Positioned.fill(
        key: ValueKey<String>('in_${currentPhoto.id}_$_replayEpoch'),
        child: outgoingPhoto != null
            ? FadeTransition(
                opacity: _fadeInOpacity,
                child: currentLayer,
              )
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

class _LetterboxBar extends StatelessWidget {
  const _LetterboxBar({
    required this.alignment,
    required this.height,
    required this.reduceMotion,
  });

  final Alignment alignment;
  final double height;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: alignment,
      child: IgnorePointer(
        child: AnimatedContainer(
          duration: Duration(milliseconds: reduceMotion ? 80 : 420),
          curve: Curves.easeOutCubic,
          width: double.infinity,
          height: height,
          color: const Color(0xFF0E0D0C),
        ),
      ),
    );
  }
}

class _HudIconButton extends StatelessWidget {
  const _HudIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        minimumSize: const Size(36, 36),
        fixedSize: const Size(36, 36),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        backgroundColor: Colors.black.withValues(alpha: 0.34),
        foregroundColor: AppTheme.viewerFg,
      ),
      icon: Icon(icon, size: 18),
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

/// 宽银幕影院运镜层（V6.1 提纯版）：
/// - 移除每帧全屏高斯模糊与开局急缩，改用前 420ms 柔暖胶片曝光呼入（alpha 0.18 → 0）
///   + 全程稳定匀速慢推（1.02 → 1.075）；
/// - 内部局部监听陀螺仪微视差与实况静音纹理，彻底隔离整页刷新。
class _CinemaMotionLayer extends StatefulWidget {
  const _CinemaMotionLayer({
    super.key,
    required this.photo,
    required this.index,
    required this.stylePreset,
    required this.isCurrentActive,
    required this.paused,
    required this.reduceMotion,
    required this.logicalWidth,
    required this.devicePixelRatio,
    required this.motionStateListenable,
  });

  final PhotoItem photo;
  final int index;
  final MemoryStylePreset stylePreset;
  final bool isCurrentActive;
  final bool paused;
  final bool reduceMotion;
  final double logicalWidth;
  final double devicePixelRatio;
  final ValueListenable<_TheaterMotionState> motionStateListenable;

  @override
  State<_CinemaMotionLayer> createState() => _CinemaMotionLayerState();
}

class _CinemaMotionLayerState extends State<_CinemaMotionLayer>
    with SingleTickerProviderStateMixin {
  static const int _motionDurationMs = 4600;
  static const double _exposureWindowFraction = 420.0 / _motionDurationMs;

  late final AnimationController _motionController;
  late final Listenable _transformListenable;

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
          );

    final BoxFit imageFit =
        widget.photo.isLandscape ? BoxFit.cover : BoxFit.contain;
    final Size viewportSize = MediaQuery.sizeOf(context);
    final TheaterKenBurnsPlan kenBurnsPlan = TheaterKenBurnsPlan.forPhoto(
      widget.photo,
      index: widget.index,
      viewportSize: viewportSize,
    );

    final Widget mediaContent = Stack(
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

    final Color exposureTint = widget.stylePreset == MemoryStylePreset.warmFilm
        ? const Color(0xFFF6DEC2)
        : const Color(0xFFF5DDE6);

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Positioned.fill(
          child: AnimatedBuilder(
            animation: widget.reduceMotion
                ? _motionController
                : _transformListenable,
            child: mediaContent,
            builder: (context, child) {
              double scale = 1.0;
              double driftX = 0.0;
              double driftY = 0.0;
              if (!widget.reduceMotion) {
                final double t = _motionController.value.clamp(0.0, 1.0);
                final Offset tilt = TiltSensorService.instance.tilt.value;
                // V10.0 人脸感知电影级 Ken Burns 运镜（无焦点时平滑回退经典中心慢推，绝不把人脸推出画外）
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
        // 柔暖胶片曝光呼入（前 420ms 暖光晕 alpha 0.18 → 0，无全屏高斯卷积）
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
        // 静态氛围暗角滤镜（恒定不变，无需随每帧重建）
        if (widget.stylePreset == MemoryStylePreset.warmFilm)
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0.0, -0.1),
                    radius: 1.05,
                    colors: <Color>[
                      AppTheme.accentGold.withValues(alpha: 0.06),
                      Colors.black.withValues(alpha: 0.34),
                    ],
                  ),
                ),
              ),
            ),
          )
        else
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    radius: 1.1,
                    colors: <Color>[
                      AppTheme.accentRoseGlow.withValues(alpha: 0.08),
                      Colors.black.withValues(alpha: 0.36),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 逐字柔焦显影字幕（局部监听时钟，前 1.1s 依次从香槟虚影聚焦成雾白衬线字）。
class _FocusRevealSubtitle extends StatelessWidget {
  const _FocusRevealSubtitle({
    super.key,
    required this.text,
    required this.elapsedMsListenable,
    required this.reduceMotion,
  });

  final String text;
  final ValueListenable<int> elapsedMsListenable;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    final baseStyle = AppTheme.captionLightStyle.copyWith(
      fontSize: 15.5,
      letterSpacing: 1.0,
    );

    if (reduceMotion) {
      return Text(text, textAlign: TextAlign.center, style: baseStyle);
    }

    final chars = text.characters.toList(growable: false);
    final totalChars = math.max(1, chars.length);
    final Widget settledText = Text(
      text,
      textAlign: TextAlign.center,
      style: baseStyle,
    );

    return ValueListenableBuilder<int>(
      valueListenable: elapsedMsListenable,
      child: settledText,
      builder: (context, elapsedMs, child) {
        if (elapsedMs >= 1100) {
          return child!;
        }
        final progress = (elapsedMs / 1100.0).clamp(0.0, 1.0);
        return Text.rich(
          TextSpan(
            children: <InlineSpan>[
              for (int i = 0; i < chars.length; i++)
                () {
                  final start = (i / totalChars) * 0.72;
                  final localT = ((progress - start) / 0.28).clamp(0.0, 1.0);
                  final ease = Curves.easeOutCubic.transform(localT);
                  final blurGlow = (1.0 - ease) * 6.0;
                  return TextSpan(
                    text: chars[i],
                    style: baseStyle.copyWith(
                      color: AppTheme.viewerFg.withValues(alpha: ease),
                      shadows: ease > 0.05 && ease < 0.98
                          ? <Shadow>[
                              Shadow(
                                color: AppTheme.accentGold.withValues(
                                  alpha: (1.0 - ease) * 0.72,
                                ),
                                blurRadius: blurGlow,
                              ),
                            ]
                          : null,
                    ),
                  );
                }(),
            ],
          ),
          textAlign: TextAlign.center,
        );
      },
    );
  }
}

/// 复古拍立得桌面剧场 + 收尾 3×3 错落拍立得回忆照片墙：
/// - 仅当前最顶层聚焦卡响应落桌动画并播放动态（实况静音纹理或动图）；
/// - 所有已落桌的底层历史卡与 3×3 收尾墙严格锁定首帧静图，杜绝多路同时解码掉帧。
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
  final int replayEpoch;

  static const List<double> _angles = <double>[
    -0.075,
    0.052,
    -0.044,
    0.068,
    -0.058,
    0.046,
    -0.062,
    0.055,
    -0.036,
  ];

  static const List<Offset> _scatterOffsets = <Offset>[
    Offset(-34, -46),
    Offset(32, -32),
    Offset(-24, 22),
    Offset(36, 28),
    Offset(-40, -14),
    Offset(26, -54),
    Offset(-22, 42),
    Offset(34, 12),
    Offset(0, 0),
  ];

  @override
  Widget build(BuildContext context) {
    final visibleCount = isEnding ? photos.length : (currentIndex + 1);

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        final double centerCardW = (w * 0.72).clamp(220.0, 310.0);
        final double centerCardH = centerCardW * 1.24;
        final double gridGap = 10.0;
        final double gridCellW =
            ((w - 40 - gridGap * 2) / 3.0).clamp(84.0, 126.0);
        final double gridCellH = gridCellW * 1.24;
        final double totalGridW = gridCellW * 3 + gridGap * 2;
        final double totalGridH = gridCellH * 3 + gridGap * 2;
        final double gridStartX = (w - totalGridW) / 2;
        final double gridStartY = ((h - totalGridH) / 2 - 18).clamp(56.0, h);

        return Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            for (int i = 0; i < visibleCount; i++)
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
                  final col = i % 3;
                  final row = i ~/ 3;
                  targetW = gridCellW;
                  targetH = gridCellH;
                  targetLeft = gridStartX + col * (gridCellW + gridGap);
                  targetTop = gridStartY + row * (gridCellH + gridGap);
                  targetScale = 1.0;
                  targetOpacity = 0.94;
                  targetAngle = baseAngle * 0.75;
                } else if (isCurrent) {
                  targetW = centerCardW;
                  targetH = centerCardH;
                  targetLeft = (w - centerCardW) / 2;
                  targetTop = (h - centerCardH) / 2 - 10;
                  targetScale = 1.0;
                  targetOpacity = 1.0;
                } else {
                  final scatter = _scatterOffsets[i % _scatterOffsets.length];
                  targetW = centerCardW;
                  targetH = centerCardH;
                  targetLeft = (w - centerCardW) / 2 + scatter.dx;
                  targetTop = (h - centerCardH) / 2 - 14 + scatter.dy;
                  targetScale = 0.84;
                  targetOpacity = 0.62;
                }

                // 仅当前顶层聚焦卡在非暂停/非减少动态下播放动态；所有底层历史卡与拼墙严格静帧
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
                      );

                final Widget paperCard = _PolaroidPaperCard(
                  photo: photo,
                  photoIndex: i,
                  compact: isEnding,
                  provider: provider,
                  motionStateListenable:
                      (isCurrent &&
                              photo.isLivePhoto &&
                              photo.hasLocalMotionVideo &&
                              !reduceMotion)
                          ? motionStateListenable
                          : null,
                  reduceMotion: reduceMotion,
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
                      final double arcDy = (1.0 - flyT) * (h * 0.42);
                      final double flyScale = 1.0 + (1.0 - flyT) * 0.08;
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
                  duration: Duration(
                    milliseconds: reduceMotion
                        ? 80
                        : (isEnding ? 720 : (isCurrent ? 90 : 480)),
                  ),
                  curve: isEnding ? Curves.easeOutCubic : Curves.easeOut,
                  left: targetLeft,
                  top: targetTop,
                  width: targetW,
                  height: targetH,
                  child: AnimatedOpacity(
                    duration: Duration(milliseconds: reduceMotion ? 60 : 380),
                    opacity: targetOpacity,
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
    final double pad = compact ? 5.0 : 12.0;
    final double bottomPad = compact ? 14.0 : 48.0;

    return Container(
      padding: EdgeInsets.fromLTRB(pad, pad, pad, bottomPad),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F2EA),
        borderRadius: BorderRadius.circular(compact ? 4 : 6),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: compact ? 0.40 : 0.52),
            blurRadius: compact ? 14 : 26,
            offset: Offset(0, compact ? 6 : 14),
          ),
        ],
      ),
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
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
          if (!compact)
            Positioned(
              left: 2,
              right: 2,
              bottom: -40,
              child: MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.15,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '${photo.timeLabel} · ${photo.caption}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.chapterQuoteStyle.copyWith(
                        fontSize: 13,
                        height: 1.25,
                        color: AppTheme.textInkDark,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      '${photo.location} · ${FilmExifHelper.tagFor(photo)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.monoMetaStyle(
                        fontSize: 10.5,
                        height: 1.2,
                        color: AppTheme.textInkMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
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
      duration: Duration(milliseconds: widget.reduceMotion ? 60 : 620),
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
                          label: '重播回忆',
                          child: SpringPressable(
                            onTap: onReplay,
                            borderRadius: 999,
                            rippleColor: AppTheme.accentGold,
                            hapticCue: 'glass_switch',
                            playGlassSound: true,
                            child: LiquidGlassContainer(
                              borderRadius: 999,
                              blurSigma: 0,
                              enableBlur: false,
                              isDark: true,
                              fillColor: const Color(0xCC241F1B),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 24,
                                vertical: 12,
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Icon(
                                    Icons.replay_rounded,
                                    size: 19,
                                    color: AppTheme.onAccent,
                                  ),
                                  SizedBox(width: 8),
                                  Text(
                                    '重播',
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      color: AppTheme.onAccent,
                                      letterSpacing: 1.4,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        SpringPressable(
                          onTap: onClose,
                          borderRadius: 999,
                          rippleColor: AppTheme.accentGold,
                          hapticCue: 'light_tap',
                          child: LiquidGlassContainer(
                            borderRadius: 999,
                            blurSigma: 0,
                            enableBlur: false,
                            isDark: true,
                            fillColor: const Color(0xCC1E1B18),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 12,
                            ),
                            child: const Text(
                              '返回画册',
                              style: TextStyle(
                                fontSize: 14,
                                color: AppTheme.textSecondary,
                                letterSpacing: 1.0,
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
        ? AppTheme.accentGold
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
  const _BokehParticlesLayer({required this.paused, required this.tintColor});

  final bool paused;
  final Color tintColor;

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
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          return CustomPaint(
            painter: _BokehPainter(
              progress: _controller.value,
              tint: widget.tintColor,
            ),
          );
        },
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
  _BokehPainter({required this.progress, required this.tint});

  final double progress;
  final Color tint;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    final paint = Paint()..blendMode = BlendMode.plus;
    for (int i = 0; i < 8; i++) {
      final phase = (progress + i * 0.13) % 1.0;
      final x =
          size.width * ((0.12 + i * 0.11 + math.sin(phase * 6.28) * 0.05));
      final y = size.height * (1.05 - phase * 1.15);
      final r = 18.0 + (i % 3) * 14.0;
      final alpha = math.sin(phase * math.pi) * 0.12;
      paint.shader = RadialGradient(
        colors: <Color>[tint.withValues(alpha: alpha), Colors.transparent],
      ).createShader(Rect.fromCircle(center: Offset(x, y), radius: r));
      canvas.drawCircle(Offset(x, y), r, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _BokehPainter oldDelegate) {
    return oldDelegate.progress != progress || oldDelegate.tint != tint;
  }
}
