import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/couple_pose_guides.dart';
import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/haptics_service.dart';
import '../services/local_media_gallery_service.dart';
import '../services/overlay_camera_service.dart';
import '../services/sound_service.dart';
import '../services/tilt_sensor_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/time_frame_result_sheet.dart';

/// 打开「跨时空同框」CameraX 叠影相机页；若本次拍摄并成功保存至少一张照片返回 `true`。
Future<bool> openTimeFrameCameraPage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  PhotoItem? initialReferencePhoto,
  String? initialTargetAlbumId,
  OverlayCameraService? cameraService,
}) async {
  final saved = await Navigator.of(context).push<bool>(
    GalleryPageRoute<bool>(
      builder: (_) => TimeFrameCameraPage(
        theme: theme,
        libraryStore: libraryStore,
        initialReferencePhoto: initialReferencePhoto,
        initialTargetAlbumId: initialTargetAlbumId,
        cameraService: cameraService,
      ),
    ),
  );
  return saved == true;
}

class TimeFrameCameraPage extends StatefulWidget {
  const TimeFrameCameraPage({
    super.key,
    required this.theme,
    required this.libraryStore,
    this.initialReferencePhoto,
    this.initialTargetAlbumId,
    this.cameraService,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final PhotoItem? initialReferencePhoto;
  final String? initialTargetAlbumId;
  final OverlayCameraService? cameraService;

  @override
  State<TimeFrameCameraPage> createState() => _TimeFrameCameraPageState();
}

class _TimeFrameCameraPageState extends State<TimeFrameCameraPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const List<double> _zoomPresets = <double>[0.5, 1.0, 2.0];

  late final OverlayCameraService _camera;
  late final AnimationController _shutterFlashCtrl;

  CameraPermissionResult? _permission;
  CameraPreviewSession? _session;
  StreamSubscription<CameraTransformEvent>? _transformSub;
  bool _initializing = true;
  bool _capturing = false;
  bool _switchingLens = false;
  bool _pickingReference = false;
  bool _buildingOutline = false;
  bool _savedAny = false;
  bool _awaitingSettings = false;
  bool _cameraClosedForBackground = false;
  int _cameraSessionEpoch = 0;
  bool _isAppForeground = true;

  String _lensFacing = OverlayCameraService.lensBack;
  String _flashMode = OverlayCameraService.flashOff;
  int _timerSeconds = 0; // 0 | 3 | 5
  int _countdownRemaining = 0;
  Timer? _countdownTimer;

  // 叠影与轮廓控制状态
  PhotoItem? _referencePhoto;
  double _overlayOpacity = 0.42; // 15% - 75%
  bool _useEdgeOutline = false;
  bool _mirrorOverlay = false;
  bool _comparingRaw = false;
  double _overlayScale = 1.0;
  Offset _overlayOffset = Offset.zero;
  double _gestureStartScale = 1.0;
  Offset _gestureStartOffset = Offset.zero;
  Offset _gestureStartFocal = Offset.zero;
  final Map<String, String> _outlineCache = <String, String>{};

  // 24 套情侣姿势引导
  bool _poseDrawerOpen = false;
  CouplePoseCategory? _poseCategory;
  CouplePoseGuide? _selectedPose;

  // 对焦框与曝光 EV 补偿反馈
  Offset? _focusPoint;
  Timer? _focusTimer;
  double _zoomRatio = 1.0;
  double _minZoom = 0.5;
  double _maxZoom = 4.0;
  double _gestureStartZoom = 1.0;
  double _lastZoomTickPreset = 1.0;
  int _lastZoomInvokeMs = 0;

  double _exposureEv = 0.0;
  double _minEv = -2.0;
  double _maxEv = 2.0;
  bool _exposureSupported = true;
  bool _draggingExposure = false;
  int _lastEvInvokeMs = 0;

  // 水平仪（复用 TiltSensorService ±1.5° 磁吸微震，局部 ValueNotifier 避免 120Hz 整页重建）
  final ValueNotifier<({double degrees, bool aligned})> _levelNotifier =
      ValueNotifier<({double degrees, bool aligned})>((
        degrees: 0.0,
        aligned: false,
      ));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _shutterFlashCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 140),
    );
    _camera = widget.cameraService ?? OverlayCameraService.instance;
    _referencePhoto = widget.initialReferencePhoto;
    TiltSensorService.instance.attach();
    TiltSensorService.instance.tilt.addListener(_onTiltUpdated);
    unawaited(_bootstrapCamera());
  }

  @override
  void dispose() {
    _isAppForeground = false;
    _cameraSessionEpoch++;
    WidgetsBinding.instance.removeObserver(this);
    _shutterFlashCtrl.dispose();
    _countdownTimer?.cancel();
    _focusTimer?.cancel();
    _transformSub?.cancel();
    TiltSensorService.instance.tilt.removeListener(_onTiltUpdated);
    TiltSensorService.instance.detach();
    _levelNotifier.dispose();
    unawaited(_camera.closeCamera());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _isAppForeground = false;
      _cameraSessionEpoch++;
      _cancelCountdown();
      _cameraClosedForBackground = true;
      _transformSub?.cancel();
      _transformSub = null;
      _outlineCache.clear();
      if (mounted &&
          (_session != null ||
              _useEdgeOutline ||
              _initializing ||
              _switchingLens)) {
        setState(() {
          _session = null;
          _useEdgeOutline = false;
          _initializing = false;
          _switchingLens = false;
        });
      }
      unawaited(_camera.closeCamera());
    } else if (state == AppLifecycleState.resumed) {
      _isAppForeground = true;
      if (_awaitingSettings) {
        _awaitingSettings = false;
        _cameraClosedForBackground = false;
        unawaited(_bootstrapCamera());
      } else if (_cameraClosedForBackground) {
        _cameraClosedForBackground = false;
        if (_permission?.granted == true) {
          unawaited(_openPreviewSession());
        } else if (_permission == null) {
          unawaited(_bootstrapCamera());
        }
      }
    }
  }

  void _onTiltUpdated() {
    if (!mounted) return;
    final dx = TiltSensorService.instance.tilt.value.dx;
    final deg = (dx * 30.0).clamp(-45.0, 45.0);
    final aligned = deg.abs() <= 1.5;
    final prev = _levelNotifier.value;
    if (aligned && !prev.aligned) {
      unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    }
    if ((deg - prev.degrees).abs() >= 0.2 || aligned != prev.aligned) {
      _levelNotifier.value = (degrees: deg, aligned: aligned);
    }
  }

  void _popCameraSafely() {
    if (_capturing || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop(_savedAny);
    }
  }

  Future<void> _bootstrapCamera() async {
    final int epoch = ++_cameraSessionEpoch;
    if (!_isAppForeground) {
      unawaited(_camera.closeCamera());
      if (mounted) setState(() => _initializing = false);
      return;
    }
    if (mounted) setState(() => _initializing = true);
    try {
      var perm = await _camera.checkPermission();
      if (!mounted || !_isAppForeground || epoch != _cameraSessionEpoch) {
        unawaited(_camera.closeCamera());
        return;
      }
      if (!perm.granted && !perm.permanentlyDenied) {
        perm = await _camera.requestPermission();
        if (!mounted || !_isAppForeground || epoch != _cameraSessionEpoch) {
          unawaited(_camera.closeCamera());
          return;
        }
      }
      setState(() => _permission = perm);
      if (!perm.granted) {
        setState(() => _initializing = false);
        return;
      }
      await _openPreviewSession(expectedEpoch: epoch);
    } catch (error) {
      DiagnosticLogService.instance.record(
        module: 'overlay_camera',
        action: 'bootstrap',
        code: error is PlatformException ? error.code : 'camera_bootstrap_fail',
      );
      if (mounted && epoch == _cameraSessionEpoch) {
        setState(() {
          _session = null;
          _initializing = false;
        });
        GlassToast.show(
          context,
          error is PlatformException
              ? DiagnosticLogService.describeStructuredError(error.code)
              : '相机初始化失败，请稍后重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted && epoch == _cameraSessionEpoch && _initializing) {
        setState(() => _initializing = false);
      }
    }
  }

  Future<void> _openPreviewSession({int? expectedEpoch}) async {
    final int epoch = expectedEpoch ?? ++_cameraSessionEpoch;
    if (!_isAppForeground) {
      unawaited(_camera.closeCamera());
      if (mounted) setState(() => _initializing = false);
      return;
    }
    if (mounted) setState(() => _initializing = true);
    try {
      final session = await _camera.openCamera(lensFacing: _lensFacing);
      if (!mounted || !_isAppForeground || epoch != _cameraSessionEpoch) {
        unawaited(_camera.closeCamera());
        return;
      }
      _transformSub?.cancel();
      _transformSub = null;
      if (session != null) {
        _transformSub = _camera.watchTransformEvents().listen((event) {
          if (!mounted ||
              !_isAppForeground ||
              epoch != _cameraSessionEpoch ||
              _session == null) {
            return;
          }
          setState(() {
            _session = _session!.copyWith(
              rotationDegrees: event.rotationDegrees,
              isFrontMirror: event.isFrontMirror,
              previewWidth: event.bufferWidth > 0 ? event.bufferWidth : null,
              previewHeight: event.bufferHeight > 0 ? event.bufferHeight : null,
              handlesCropAndRotation: event.handlesCropAndRotation,
              sensorOrientation: event.sensorOrientation,
              displayRotation: event.displayRotation,
            );
          });
        });
      }
      setState(() {
        _session = session;
        if (session != null) {
          _minZoom = session.minZoom.clamp(0.4, 1.0);
          _maxZoom = math.max(
            _minZoom,
            session.maxZoom >= _minZoom ? session.maxZoom : 4.0,
          );
          _zoomRatio = 1.0.clamp(_minZoom, _maxZoom);
          _exposureEv = 0.0;
        }
        _initializing = false;
      });
      if (session != null) {
        unawaited(_syncCameraCapabilities(epoch));
      }
    } catch (error) {
      DiagnosticLogService.instance.record(
        module: 'overlay_camera',
        action: 'open_preview',
        code: error is PlatformException ? error.code : 'open_camera_failed',
      );
      if (mounted && epoch == _cameraSessionEpoch) {
        _transformSub?.cancel();
        _transformSub = null;
        setState(() {
          _session = null;
          _initializing = false;
        });
        GlassToast.show(
          context,
          error is PlatformException
              ? DiagnosticLogService.describeStructuredError(error.code)
              : '无法打开相机预览，请关闭占用相机的应用后重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted && epoch == _cameraSessionEpoch && _initializing) {
        setState(() => _initializing = false);
      }
    }
  }

  Future<void> _syncCameraCapabilities(int epoch) async {
    try {
      final caps = await _camera.getCameraCapabilities();
      if (!mounted ||
          !_isAppForeground ||
          epoch != _cameraSessionEpoch ||
          _session == null) {
        return;
      }
      setState(() {
        final double safeMinZoom = caps.minZoom.isFinite && caps.minZoom > 0
            ? caps.minZoom
            : 0.5;
        final double safeMaxZoom = caps.maxZoom.isFinite
            ? math.max(safeMinZoom, caps.maxZoom)
            : math.max(safeMinZoom, 4.0);
        _minZoom = safeMinZoom;
        _maxZoom = safeMaxZoom;
        _zoomRatio = caps.zoomRatio.clamp(_minZoom, _maxZoom);
        _exposureSupported = caps.exposureSupported;
        final double safeMinEv = caps.minEv.isFinite ? caps.minEv : -2.0;
        final double safeMaxEv = caps.maxEv.isFinite
            ? math.max(safeMinEv, caps.maxEv)
            : math.max(safeMinEv, 2.0);
        _minEv = safeMinEv;
        _maxEv = safeMaxEv;
        _exposureEv = caps.ev.clamp(_minEv, _maxEv);
      });
    } catch (_) {
      // 设备能力同步失败时保留默认参数，不中断取景。
    }
  }

  Future<void> _applyZoomRatio(
    double targetRatio, {
    bool isPresetTap = false,
  }) async {
    if (_session == null || !targetRatio.isFinite) return;
    final double lowerZoom = math.min(
      isPresetTap ? 0.5 : _minZoom,
      _maxZoom,
    );
    final double clamped = targetRatio.clamp(lowerZoom, _maxZoom);
    if (isPresetTap) {
      unawaited(HapticsService.instance.trigger(HapticCue.crownTick));
    } else {
      for (final preset in _zoomPresets) {
        if ((clamped - preset).abs() <= 0.05 &&
            (_lastZoomTickPreset - preset).abs() > 0.08) {
          _lastZoomTickPreset = preset;
          unawaited(HapticsService.instance.trigger(HapticCue.crownTick));
          break;
        }
      }
    }
    setState(() {
      _zoomRatio = clamped;
    });
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (!isPresetTap && nowMs - _lastZoomInvokeMs < 18) return;
    _lastZoomInvokeMs = nowMs;
    final res = await _camera.setZoomRatio(ratio: clamped);
    if (!mounted) return;
    if (res.ok && (res.zoomRatio - _zoomRatio).abs() > 0.02) {
      setState(() {
        _minZoom = res.minZoom;
        _maxZoom = res.maxZoom;
        _zoomRatio = res.zoomRatio;
      });
    }
  }

  Future<void> _applyExposureEv(double targetEv, {bool force = false}) async {
    if (_session == null || !_exposureSupported || !targetEv.isFinite) return;
    final double safeMaxEv = math.max(_minEv, _maxEv);
    final double clamped = targetEv.clamp(_minEv, safeMaxEv);
    setState(() {
      _exposureEv = clamped;
    });
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (!force && nowMs - _lastEvInvokeMs < 24) return;
    _lastEvInvokeMs = nowMs;
    await _camera.setExposureCompensation(ev: clamped);
  }

  void _scheduleFocusAutoHide({int delayMs = 2600}) {
    _focusTimer?.cancel();
    _focusTimer = Timer(Duration(milliseconds: delayMs), () {
      if (mounted && !_draggingExposure) {
        setState(() => _focusPoint = null);
      }
    });
  }

  void _triggerShutterFlashFeedback() {
    if (AppMotion.reduceMotionOf(context)) return;
    _shutterFlashCtrl.forward(from: 0.0);
  }

  Future<void> _retryPermissionOrSettings() async {
    V3HapticsBridge.trigger('light_tap');
    if (_permission?.permanentlyDenied == true) {
      _awaitingSettings = true;
      final opened = await LocalMediaGalleryService.instance.openAppSettings();
      if (opened || !mounted) return;
      _awaitingSettings = false;
    }
    await _bootstrapCamera();
  }

  Future<void> _switchLens() async {
    if (_session == null || _capturing || _switchingLens || _initializing) {
      return;
    }
    _cancelCountdown();
    V3HapticsBridge.trigger('light_tap');
    final int epoch = ++_cameraSessionEpoch;
    final next = _lensFacing == OverlayCameraService.lensBack
        ? OverlayCameraService.lensFront
        : OverlayCameraService.lensBack;
    setState(() => _switchingLens = true);
    try {
      final switched = await _camera.switchLens(lensFacing: next);
      if (!mounted || !_isAppForeground || epoch != _cameraSessionEpoch) {
        unawaited(_camera.closeCamera());
        return;
      }
      if (switched == null) {
        GlassToast.show(
          context,
          '切换镜头未成功，请重试',
          theme: widget.theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      setState(() {
        _lensFacing = next;
        _session = switched;
        final double safeMin =
            switched.minZoom.isFinite && switched.minZoom > 0
            ? switched.minZoom
            : 0.5;
        final double safeMax = math.max(
          safeMin,
          switched.maxZoom.isFinite ? switched.maxZoom : 4.0,
        );
        _minZoom = safeMin;
        _maxZoom = safeMax;
        _zoomRatio = 1.0.clamp(safeMin, safeMax);
        _exposureEv = 0.0;
      });
      unawaited(_syncCameraCapabilities(epoch));
    } catch (error) {
      DiagnosticLogService.instance.record(
        module: 'overlay_camera',
        action: 'switch_lens',
        code: error is PlatformException ? error.code : 'switch_lens_failed',
      );
      if (mounted && epoch == _cameraSessionEpoch) {
        GlassToast.show(
          context,
          error is PlatformException
              ? DiagnosticLogService.describeStructuredError(error.code)
              : '切换镜头失败，请重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _switchingLens = false);
      }
    }
  }

  Future<void> _cycleFlashMode() async {
    if (_session == null || !_session!.hasFlash) return;
    V3HapticsBridge.trigger('light_tap');
    final next = switch (_flashMode) {
      OverlayCameraService.flashOff => OverlayCameraService.flashAuto,
      OverlayCameraService.flashAuto => OverlayCameraService.flashOn,
      _ => OverlayCameraService.flashOff,
    };
    final ok = await _camera.setFlashMode(mode: next);
    if (!mounted) return;
    if (ok) {
      setState(() => _flashMode = next);
    }
  }

  void _cycleTimerSeconds() {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _timerSeconds = switch (_timerSeconds) {
        0 => 3,
        3 => 5,
        _ => 0,
      };
    });
  }

  Future<String?> _resolveValidCachedOutlinePath(String sourcePath) async {
    final cached = _outlineCache[sourcePath];
    if (cached == null || cached.trim().isEmpty) return null;
    if (!await File(cached).exists()) {
      _outlineCache.remove(sourcePath);
      return null;
    }
    return cached;
  }

  Future<void> _toggleEdgeOutline() async {
    if (_buildingOutline) return;
    final ref = _referencePhoto;
    if (ref == null) return;
    V3HapticsBridge.trigger('light_tap');
    if (_useEdgeOutline) {
      setState(() => _useEdgeOutline = false);
      return;
    }
    setState(() => _buildingOutline = true);
    try {
      final existing = await _resolveValidCachedOutlinePath(ref.assetPath);
      if (!mounted || _referencePhoto?.assetPath != ref.assetPath) return;
      if (existing != null) {
        setState(() => _useEdgeOutline = true);
        return;
      }
      final outlinePath = await _camera.buildEdgeOutline(
        sourcePath: ref.assetPath,
        maxEdge: 640,
      );
      final outlineReady =
          outlinePath != null &&
          outlinePath.isNotEmpty &&
          await File(outlinePath).exists();
      if (!mounted || _referencePhoto?.assetPath != ref.assetPath) return;
      if (outlineReady) {
        setState(() {
          _outlineCache[ref.assetPath] = outlinePath;
          _useEdgeOutline = true;
        });
      } else {
        GlassToast.show(
          context,
          '暂未能提取轮廓线稿，已保持半透明叠影',
          theme: widget.theme,
          icon: Icons.info_outline_rounded,
        );
      }
    } catch (error) {
      DiagnosticLogService.instance.record(
        module: 'overlay_camera',
        action: 'edge_outline',
        code: error is PlatformException ? error.code : 'outline_failed',
      );
      if (mounted) {
        GlassToast.show(
          context,
          '暂未能提取轮廓线稿，已保持半透明叠影',
          theme: widget.theme,
          icon: Icons.info_outline_rounded,
        );
      }
    } finally {
      if (mounted && _buildingOutline) {
        setState(() => _buildingOutline = false);
      }
    }
  }

  void _resetOverlayTransform() {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _overlayScale = 1.0;
      _overlayOffset = Offset.zero;
      _mirrorOverlay = false;
    });
  }

  void _onShutterPressed() {
    if (_session == null ||
        _capturing ||
        _switchingLens ||
        _pickingReference) {
      return;
    }
    if (_countdownRemaining > 0) {
      _cancelCountdown();
      return;
    }
    if (_timerSeconds > 0) {
      V3HapticsBridge.trigger('light_tap');
      setState(() => _countdownRemaining = _timerSeconds);
      _countdownTimer?.cancel();
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        if (_countdownRemaining <= 1) {
          timer.cancel();
          setState(() => _countdownRemaining = 0);
          unawaited(_executeCapture());
        } else {
          V3HapticsBridge.trigger('light_tap');
          setState(() => _countdownRemaining -= 1);
        }
      });
      return;
    }
    unawaited(_executeCapture());
  }

  void _cancelCountdown() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    if (mounted && _countdownRemaining > 0) {
      setState(() => _countdownRemaining = 0);
    }
  }

  Future<void> _executeCapture() async {
    if (_capturing ||
        _switchingLens ||
        _pickingReference ||
        _session == null) {
      return;
    }
    unawaited(HapticsService.instance.trigger(HapticCue.glassSwitch));
    unawaited(SoundService.instance.playSfx(AppSoundEffect.shutter));
    _triggerShutterFlashFeedback();
    setState(() => _capturing = true);
    try {
      final result = await _camera.capturePhoto(
        mirrorHorizontal:
            _lensFacing == OverlayCameraService.lensFront && _mirrorOverlay,
        spaceSaver: widget.libraryStore.spaceSaverEnabled,
      );
      if (!mounted) return;
      if (!result.ok || result.record == null) {
        GlassToast.show(
          context,
          DiagnosticLogService.describeStructuredError(result.errorCode),
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
        return;
      }

      final outcome = await showTimeFrameResultSheet(
        context,
        theme: widget.theme,
        libraryStore: widget.libraryStore,
        capturedRecord: result.record!,
        referencePhoto: _referencePhoto,
        initialTargetAlbumId: widget.initialTargetAlbumId,
        cameraService: _camera,
      );
      if (!mounted) return;
      if (outcome?.saved == true) {
        _savedAny = true;
        GlassToast.show(
          context,
          '已收录进相册',
          theme: widget.theme,
          icon: Icons.check_circle_outline_rounded,
        );
      }
    } catch (error) {
      DiagnosticLogService.instance.record(
        module: 'overlay_camera',
        action: 'capture',
        code: error is PlatformException ? error.code : 'capture_failed',
      );
      if (mounted) {
        GlassToast.show(
          context,
          error is PlatformException
              ? DiagnosticLogService.describeStructuredError(error.code)
              : '拍摄未能完成，请重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _capturing = false);
      }
    }
  }

  /// 打开公开相册参考底图选择面板（严格仅展示公开活跃照片，绝不露出暗室与回收站）。
  Future<void> _openReferencePhotoPicker() async {
    if (_capturing || _pickingReference) return;
    _cancelCountdown();
    V3HapticsBridge.trigger('light_tap');
    setState(() => _pickingReference = true);
    try {
      final trashedIds = widget.libraryStore.trashItems
          .expand((item) => item.allPhotos)
          .map((photo) => photo.id)
          .toSet();
      final publicEntries = widget.libraryStore.orderedPhotoEntries
          .where((entry) {
            final p = entry.photo;
            if (trashedIds.contains(p.id)) return false;
            final normalized = p.assetPath.replaceAll('\\', '/').toLowerCase();
            if (normalized.contains('/private_vault/') ||
                normalized.contains('/vault_media/') ||
                normalized.endsWith('.wyv')) {
              return false;
            }
            return true;
          })
          .toList(growable: false);

      final chosen = await showGalleryModalSheet<PhotoItem?>(
        context: context,
        theme: widget.theme,
        sheetKey: const Key('camera_ref_photo_sheet'),
        maxHeightFactor: 0.76,
        contentPadding: EdgeInsets.zero,
        themeListenable: widget.libraryStore,
        themeResolver: () => AdaptivePhotoTheme.fromGalleryTheme(
          themeId: widget.libraryStore.effectiveGalleryTheme(),
          ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
        ),
        builder: (sheetCtx) => _PublicReferencePhotoSheet(
          theme: GalleryModalSheetScope.themeOf(sheetCtx) ?? widget.theme,
          entries: publicEntries,
          selectedPhotoId: _referencePhoto?.id,
        ),
      );
      if (!mounted) return;
      if (chosen == null) return;
      if (chosen.id == '__clear_ref__') {
        setState(() {
          _referencePhoto = null;
          _useEdgeOutline = false;
          _overlayScale = 1.0;
          _overlayOffset = Offset.zero;
        });
        return;
      }
      setState(() {
        _referencePhoto = chosen;
        _useEdgeOutline = false;
        _overlayScale = 1.0;
        _overlayOffset = Offset.zero;
      });
    } finally {
      if (mounted) {
        setState(() => _pickingReference = false);
      }
    }
  }

  void _handleTapFocus(TapUpDetails details, Size viewportSize) {
    if (_session == null || viewportSize.width <= 0 || viewportSize.height <= 0) {
      return;
    }
    final local = details.localPosition;
    final nx = (local.dx / viewportSize.width).clamp(0.0, 1.0);
    final ny = (local.dy / viewportSize.height).clamp(0.0, 1.0);
    V3HapticsBridge.trigger('light_tap');
    unawaited(_camera.focusAt(x: nx, y: ny));
    setState(() => _focusPoint = local);
    _scheduleFocusAutoHide(delayMs: 2600);
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final hasCamera = _session != null;
    final permissionDenied = _permission != null && !_permission!.granted;

    final Color bgColor = hasCamera ? const Color(0xFF0E0D0C) : theme.canvasBase;
    final Brightness iconBrightness = hasCamera
        ? Brightness.light
        : theme.statusBarIconBrightness;
    final Brightness iosStatusBarBrightness = hasCamera
        ? Brightness.dark
        : (theme.isLight ? Brightness.light : Brightness.dark);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: iconBrightness,
        statusBarBrightness: iosStatusBarBrightness,
        systemNavigationBarColor: bgColor,
        systemNavigationBarIconBrightness: iconBrightness,
      ),
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop || _capturing) return;
          _popCameraSafely();
        },
        child: Scaffold(
          key: const Key('time_frame_camera_page'),
          backgroundColor: bgColor,
          body: SafeArea(
            child: _initializing
                ? Center(
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: theme.accent,
                    ),
                  )
                : (permissionDenied || !hasCamera)
                ? _buildUnavailableState(
                    theme,
                    permissionDenied: permissionDenied,
                  )
                : _buildLiveCameraStage(theme),
          ),
        ),
      ),
    );
  }

  Widget _buildUnavailableState(
    AdaptivePhotoTheme theme, {
    required bool permissionDenied,
  }) {
    final isPerm = _permission?.permanentlyDenied == true;
    return Column(
      children: <Widget>[
        Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
            child: GalleryBackButton(
              key: const Key('camera_close_btn'),
              theme: theme,
              enabled: !_capturing,
              tooltip: '关闭相机',
              onTap: _popCameraSafely,
            ),
          ),
        ),
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: OpticalSurfaceCard(
                key: const Key('camera_unavailable_card'),
                theme: theme,
                color: theme.paperFrameBg,
                borderRadius: 22,
                borderColor: theme.cardBorderColor,
                borderWidth: 0.6,
                padding: const EdgeInsets.all(22),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 360),
                  child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: theme.surfaceSecondary,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.camera_alt_outlined,
                        size: 24,
                        color: theme.accent,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      permissionDenied ? '需要相机权限以开启跨时空同框' : '当前设备暂未能打开相机',
                      textAlign: TextAlign.center,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: theme.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      permissionDenied
                          ? (isPerm
                                ? '相机权限已被关闭，可前往系统设置开启后继续使用叠影重拍与 24 套情侣姿势引导。'
                                : '授权后可使用实时半透明叠影、Sobel 白轮廓线稿与水平仪，100% 本地离线拍摄。')
                          : '未检测到可用摄像头或硬件正被占用，请关闭其他相机应用后重试。',
                      textAlign: TextAlign.center,
                      style: ThemeTypography.bodyStyle(
                        color: theme.textSecondary,
                        fontSize: 13,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 18),
                    SizedBox(
                      width: double.infinity,
                      child: SpringPressable(
                        key: const Key('camera_retry_permission_btn'),
                        onTap: permissionDenied
                            ? _retryPermissionOrSettings
                            : _openPreviewSession,
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          decoration: BoxDecoration(
                            color: theme.controlActiveBg,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            permissionDenied
                                ? (isPerm ? '前往系统设置开启' : '授予相机权限')
                                : '重试打开相机',
                            style: ThemeTypography.bodyStyle(
                              color: theme.controlActiveFg,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextButton(
                      onPressed: _capturing ? null : _popCameraSafely,
                      child: Text(
                        '返回相册',
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 13,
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
      ],
    );
  }

  Widget _buildLiveCameraStage(AdaptivePhotoTheme theme) {
    final session = _session!;
    final ref = _referencePhoto;
    final outlinePath = ref != null ? _outlineCache[ref.assetPath] : null;
    final geometry = CameraPreviewGeometry.resolve(session);
    Widget textureContent = SizedBox(
      key: const Key('camera_preview_sized_box'),
      width: geometry.textureWidth,
      height: geometry.textureHeight,
      child: Texture(textureId: session.textureId),
    );
    if (geometry.compensationQuarterTurns != 0) {
      textureContent = RotatedBox(
        key: const Key('camera_preview_rotated_box'),
        quarterTurns: geometry.compensationQuarterTurns,
        child: textureContent,
      );
    }
    if (geometry.applyDartFrontMirror) {
      textureContent = Transform.flip(
        key: const Key('camera_preview_front_mirror'),
        flipX: true,
        child: textureContent,
      );
    }

    final spec = AppWindowSpec.of(context);
    final bool useLandscapeRail =
        spec.useCompactSplit || (spec.isLandscape && spec.width >= 640.0);
    final Widget viewfinder = _buildViewfinderStage(
      theme,
      textureContent: textureContent,
      ref: ref,
      outlinePath: outlinePath,
      isLandscapeRail: useLandscapeRail,
      isCompactHeight: spec.isCompactHeight,
    );

    if (useLandscapeRail) {
      final double railWidth = spec.width >= 1024.0
          ? 176.0
          : (spec.width >= 880.0 ? 156.0 : 144.0);
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
              child: viewfinder,
            ),
          ),
          SizedBox(
            width: railWidth,
            child: _buildLandscapeControlRail(
              theme,
              session,
              compact: spec.isCompactHeight,
              hasRef: ref != null,
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // 顶栏极简操控条
        _buildTopControls(theme, session),
        // 中央取景画布
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: viewfinder,
          ),
        ),
        // 叠影微调与透明度滑块栏（有参考图时自动呈现）
        if (ref != null) _buildOverlayAdjustBar(theme),
        // 可展开的 24 套纯矢量情侣姿势横滑抽屉
        if (_poseDrawerOpen) _buildPoseDrawer(theme),
        // 底部快门与功能栏
        _buildBottomShutterBar(theme),
      ],
    );
  }

  Widget _buildViewfinderStage(
    AdaptivePhotoTheme theme, {
    required Widget textureContent,
    required PhotoItem? ref,
    required String? outlinePath,
    required bool isLandscapeRail,
    required bool isCompactHeight,
  }) {
    return ClipRRect(
      key: const Key('camera_viewfinder_stage'),
      borderRadius: BorderRadius.circular(20),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final viewport = Size(
            constraints.maxWidth,
            constraints.maxHeight,
          );
          return GestureDetector(
            key: const Key('camera_viewport_gesture'),
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) => _handleTapFocus(details, viewport),
            onLongPressStart: (_) => setState(() => _comparingRaw = true),
            onLongPressEnd: (_) => setState(() => _comparingRaw = false),
            onLongPressCancel: () => setState(() => _comparingRaw = false),
            onScaleStart: (details) {
              _gestureStartScale = _overlayScale;
              _gestureStartOffset = _overlayOffset;
              _gestureStartFocal = details.localFocalPoint;
              _gestureStartZoom = _zoomRatio;
            },
            onScaleUpdate: (details) {
              if (_comparingRaw) return;
              if (_referencePhoto == null) {
                if (details.pointerCount >= 2 &&
                    (details.scale - 1.0).abs() > 0.01) {
                  unawaited(
                    _applyZoomRatio(_gestureStartZoom * details.scale),
                  );
                }
                return;
              }
              setState(() {
                final double nextScale =
                    (_gestureStartScale * details.scale).clamp(0.5, 2.5);
                final Offset rawOffset =
                    _gestureStartOffset +
                    (details.localFocalPoint - _gestureStartFocal);
                final double maxDx = math.max(
                  80.0,
                  viewport.width * 0.75 * math.max(1.0, nextScale),
                );
                final double maxDy = math.max(
                  80.0,
                  viewport.height * 0.75 * math.max(1.0, nextScale),
                );
                _overlayScale = nextScale;
                _overlayOffset = Offset(
                  rawOffset.dx.clamp(-maxDx, maxDx),
                  rawOffset.dy.clamp(-maxDy, maxDy),
                );
              });
            },
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                // 1. CameraX 120Hz 零拷贝纹理（严格尊重 handlesCropAndRotation，避免硬件已转正时二次旋转/拉伸）
                ColoredBox(
                  color: const Color(0xFF141312),
                  child: FittedBox(
                    fit: BoxFit.cover,
                    clipBehavior: Clip.hardEdge,
                    child: textureContent,
                  ),
                ),
                // 2. 叠影旧照或 Sobel 白色轮廓层
                if (ref != null && !_comparingRaw)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: Transform.translate(
                        offset: _overlayOffset,
                        child: Transform.scale(
                          scale: _overlayScale,
                          child: Transform.flip(
                            flipX: _mirrorOverlay,
                            child: Image(
                              key: ValueKey<String>(
                                _useEdgeOutline && outlinePath != null
                                    ? 'camera_outline_layer'
                                    : 'camera_ghost_layer',
                              ),
                              opacity: AlwaysStoppedAnimation<double>(
                                _useEdgeOutline
                                    ? (_overlayOpacity + 0.2).clamp(0.35, 0.95)
                                    : _overlayOpacity,
                              ),
                              image: _useEdgeOutline && outlinePath != null
                                  ? ResizeImage.resizeIfNeeded(
                                      960,
                                      null,
                                      FileImage(File(outlinePath)),
                                    )
                                  : PhotoImageProviders.cover(
                                      ref.assetPath,
                                      cacheWidth: 960,
                                    ),
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) =>
                                  const SizedBox.shrink(),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                // 3. 24 套纯矢量情侣姿势线稿层
                if (_selectedPose != null && !_comparingRaw)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: CustomPaint(
                        key: ValueKey<String>(
                          'camera_pose_canvas_${_selectedPose!.id}',
                        ),
                        painter: CouplePoseGuidePainter(
                          pose: _selectedPose!,
                          color: const Color(0xE0FFFFFF),
                          strokeWidth: 1.9,
                          showGuideGrid: true,
                        ),
                      ),
                    ),
                  ),
                // 4. ±1.5° 水平仪微震吸附提示条（局部 ValueListenableBuilder，0 整页 setState）
                Positioned(
                  top: 12,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: Center(
                      child: ValueListenableBuilder<
                          ({double degrees, bool aligned})>(
                        valueListenable: _levelNotifier,
                        builder: (_, level, _) => _LevelIndicatorPill(
                          key: const Key('camera_level_indicator'),
                          degrees: level.degrees,
                          aligned: level.aligned,
                          accent: theme.accent,
                          onAccent: theme.onAccent,
                        ),
                      ),
                    ),
                  ),
                ),
                // 5. 快捷焦段刻度胶囊（0.5× / 1× / 2×）与状态提示 / 横屏悬浮姿势抽屉
                if (isLandscapeRail && _poseDrawerOpen)
                  Positioned(
                    bottom: 8,
                    left: 8,
                    right: 8,
                    child: _buildPoseDrawer(theme, compact: isCompactHeight),
                  )
                else
                  Positioned(
                    bottom: 12,
                    left: 12,
                    right: 12,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        if (_comparingRaw || _selectedPose != null) ...<Widget>[
                          IgnorePointer(
                            child: Center(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xA6171615),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  _comparingRaw
                                      ? '正在对比纯实景 · 松手恢复叠影'
                                      : _selectedPose!.tip,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: const Color(0xFFFAF8F5),
                                    fontSize: 11.5,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],
                        _buildZoomPresetStrip(theme),
                      ],
                    ),
                  ),
                // 6. 点按对焦环 + 紧邻上下滑动曝光 EV 补偿滑杆
                if (_focusPoint case final pt?)
                  _buildFocusAndExposureOverlay(
                    pt: pt,
                    viewport: viewport,
                    theme: theme,
                  ),
                // 6b. 零黑屏快门闪白微反馈层
                Positioned.fill(
                  child: IgnorePointer(
                    child: AnimatedBuilder(
                      animation: _shutterFlashCtrl,
                      builder: (context, _) {
                        if (!_shutterFlashCtrl.isAnimating &&
                            _shutterFlashCtrl.value == 0.0) {
                          return const SizedBox.shrink();
                        }
                        final double t = _shutterFlashCtrl.value;
                        final double alpha =
                            ((1.0 - t) * 0.56).clamp(0.0, 0.56);
                        if (alpha <= 0.004) {
                          return const SizedBox.shrink();
                        }
                        return ColoredBox(
                          key: const Key('camera_shutter_flash_overlay'),
                          color: Colors.white.withValues(alpha: alpha),
                        );
                      },
                    ),
                  ),
                ),
                // 7. 3s/5s 倒计时大字
                if (_countdownRemaining > 0)
                  Center(
                    child: Container(
                      key: const Key('camera_countdown_badge'),
                      width: 84,
                      height: 84,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: const Color(0x99171615),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: const Color(0x55FFFFFF),
                          width: 1.0,
                        ),
                      ),
                      child: Text(
                        '$_countdownRemaining',
                        style: ThemeTypography.numeralStyle(
                          color: const Color(0xFFFFFFFF),
                          fontSize: 38,
                          fontWeight: FontWeight.w700,
                        ),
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

  Widget _buildLandscapeControlRail(
    AdaptivePhotoTheme theme,
    CameraPreviewSession session, {
    required bool compact,
    required bool hasRef,
  }) {
    final flashIcon = switch (_flashMode) {
      OverlayCameraService.flashAuto => Icons.flash_auto_rounded,
      OverlayCameraService.flashOn => Icons.flash_on_rounded,
      _ => Icons.flash_off_rounded,
    };
    final AdaptivePhotoTheme darkChromeTheme = theme.isLight
        ? AdaptivePhotoTheme.fallbackDark
        : theme;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final double minH = math.max(0.0, constraints.maxHeight - 16.0);
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(6, 8, 10, 8),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: minH),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Align(
                        alignment: Alignment.centerRight,
                        child: GalleryBackButton(
                          key: const Key('camera_close_btn'),
                          theme: darkChromeTheme,
                          enabled: !_capturing,
                          translucent: true,
                          tooltip: '关闭相机',
                          onTap: _popCameraSafely,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        alignment: WrapAlignment.center,
                        children: <Widget>[
                          if (session.hasFlash)
                            _topPillButton(
                              buttonKey: const Key('camera_flash_btn'),
                              icon: flashIcon,
                              label: switch (_flashMode) {
                                OverlayCameraService.flashAuto => '自动',
                                OverlayCameraService.flashOn => '常亮',
                                _ => '关',
                              },
                              active:
                                  _flashMode != OverlayCameraService.flashOff,
                              theme: theme,
                              onTap: _capturing ? null : _cycleFlashMode,
                            ),
                          _topPillButton(
                            buttonKey: const Key('camera_timer_btn'),
                            icon: Icons.timer_outlined,
                            label:
                                _timerSeconds > 0 ? '${_timerSeconds}s' : '定时',
                            active: _timerSeconds > 0,
                            theme: theme,
                            onTap: _capturing ? null : _cycleTimerSeconds,
                          ),
                          if (session.hasFront && session.hasBack)
                            _topPillButton(
                              buttonKey: const Key('camera_switch_lens_btn'),
                              icon: Icons.cameraswitch_outlined,
                              label: _lensFacing ==
                                      OverlayCameraService.lensFront
                                  ? '前摄'
                                  : '后摄',
                              active: false,
                              theme: theme,
                              onTap: (_capturing || _switchingLens)
                                  ? null
                                  : _switchLens,
                            ),
                        ],
                      ),
                    ],
                  ),
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: compact ? 8 : 14),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _buildShutterButton(
                          theme,
                          diameter: compact ? 62.0 : 70.0,
                        ),
                        SizedBox(height: compact ? 8 : 12),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          alignment: WrapAlignment.center,
                          children: <Widget>[
                            _bottomActionTool(
                              buttonKey: const Key('camera_pick_ref_btn'),
                              icon: Icons.photo_library_outlined,
                              label: _referencePhoto != null ? '换旧照' : '选旧照',
                              active: _referencePhoto != null,
                              accent: theme.accent,
                              compact: compact,
                              onTap: (_capturing || _pickingReference)
                                  ? null
                                  : _openReferencePhotoPicker,
                            ),
                            _bottomActionTool(
                              buttonKey: const Key('camera_pose_toggle_btn'),
                              icon: Icons.accessibility_new_rounded,
                              label: _selectedPose?.name ?? '24 套姿势',
                              active: _poseDrawerOpen || _selectedPose != null,
                              accent: theme.accent,
                              compact: compact,
                              onTap: () {
                                V3HapticsBridge.trigger('light_tap');
                                setState(
                                  () => _poseDrawerOpen = !_poseDrawerOpen,
                                );
                              },
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (hasRef)
                    _buildCompactOverlayAdjustColumn(theme)
                  else
                    const SizedBox(height: 4),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildCompactOverlayAdjustColumn(AdaptivePhotoTheme theme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      decoration: BoxDecoration(
        color: const Color(0xCC1C1A18),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0x28FFFFFF), width: 0.6),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            '叠影 ${(_overlayOpacity * 100).round()}%',
            style: ThemeTypography.numeralStyle(
              color: const Color(0xCCFAF8F5),
              fontSize: 11,
            ),
          ),
          Slider(
            key: const Key('camera_opacity_slider'),
            value: _overlayOpacity,
            min: 0.15,
            max: 0.75,
            activeColor: theme.accent,
            inactiveColor: const Color(0x40FFFFFF),
            onChanged: (v) => setState(() => _overlayOpacity = v),
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            alignment: WrapAlignment.center,
            children: <Widget>[
              _topPillButton(
                buttonKey: const Key('camera_outline_btn'),
                icon: Icons.auto_fix_high_outlined,
                label: _buildingOutline
                    ? '提取中…'
                    : (_useEdgeOutline ? '白轮廓已开' : '白轮廓'),
                active: _useEdgeOutline,
                theme: theme,
                onTap: _buildingOutline ? null : _toggleEdgeOutline,
              ),
              _topPillButton(
                buttonKey: const Key('camera_mirror_btn'),
                icon: Icons.flip_rounded,
                label: '镜像',
                active: _mirrorOverlay,
                theme: theme,
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  setState(() => _mirrorOverlay = !_mirrorOverlay);
                },
              ),
              _topPillButton(
                buttonKey: const Key('camera_reset_overlay_btn'),
                icon: Icons.restart_alt_rounded,
                label: '复位',
                active: false,
                theme: theme,
                onTap: _resetOverlayTransform,
              ),
              _topPillButton(
                buttonKey: const Key('camera_clear_ref_btn'),
                icon: Icons.layers_clear_outlined,
                label: '移除',
                active: false,
                theme: theme,
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  setState(() {
                    _referencePhoto = null;
                    _useEdgeOutline = false;
                  });
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildZoomPresetStrip(AdaptivePhotoTheme theme) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    return Center(
      child: Container(
        key: const Key('camera_zoom_preset_bar'),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
        decoration: BoxDecoration(
          color: const Color(0x9E161412),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: const Color(0x33FFFFFF), width: 0.6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: _zoomPresets.map((preset) {
            final bool active = (_zoomRatio - preset).abs() <= 0.16;
            final String label = preset == 0.5
                ? '0.5×'
                : '${preset.toStringAsFixed(0)}×';
            return Semantics(
              button: true,
              selected: active,
              label: '焦段 $label',
              child: GestureDetector(
                key: ValueKey<String>('camera_zoom_preset_$preset'),
                behavior: HitTestBehavior.opaque,
                onTap: () => unawaited(
                  _applyZoomRatio(preset, isPresetTap: true),
                ),
                child: AnimatedContainer(
                  duration: reduceMotion
                      ? Duration.zero
                      : AppMotion.quickSwitch,
                  curve: AppMotion.switchCurve,
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4.5,
                  ),
                  decoration: BoxDecoration(
                    color: active ? theme.accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    active && (_zoomRatio - preset).abs() > 0.04
                        ? '${_zoomRatio.toStringAsFixed(1)}×'
                        : label,
                    style: ThemeTypography.monoMetaStyle(
                      color: active ? theme.onAccent : const Color(0xE0FAF8F5),
                      fontSize: 11,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            );
          }).toList(growable: false),
        ),
      ),
    );
  }

  Widget _buildFocusAndExposureOverlay({
    required Offset pt,
    required Size viewport,
    required AdaptivePhotoTheme theme,
  }) {
    const double ringSize = 56.0;
    const double sliderW = 40.0;
    const double sliderH = 112.0;
    final double maxRingLeft = math.max(6.0, viewport.width - ringSize - 6.0);
    final double ringLeft = (pt.dx - ringSize * 0.5).clamp(6.0, maxRingLeft);
    final double maxRingTop = math.max(6.0, viewport.height - ringSize - 6.0);
    final double ringTop = (pt.dy - ringSize * 0.5).clamp(6.0, maxRingTop);
    final bool placeSliderOnLeft =
        ringLeft + ringSize + sliderW + 10 > viewport.width;
    final double maxSliderLeft = math.max(4.0, viewport.width - sliderW);
    final double sliderLeft = placeSliderOnLeft
        ? (ringLeft - sliderW - 6).clamp(4.0, maxSliderLeft)
        : (ringLeft + ringSize + 6).clamp(4.0, maxSliderLeft);
    final double maxSliderTop = math.max(8.0, viewport.height - sliderH - 8.0);
    final double sliderTop = (ringTop + ringSize * 0.5 - sliderH * 0.5).clamp(
      8.0,
      maxSliderTop,
    );
    final double evRange = (_maxEv - _minEv).abs() > 0.01
        ? (_maxEv - _minEv)
        : 4.0;
    final double normalizedEv = ((_exposureEv - _minEv) / evRange).clamp(
      0.0,
      1.0,
    );
    final String evLabel =
        '${_exposureEv >= 0 ? '+' : ''}${_exposureEv.toStringAsFixed(1)}';

    return Stack(
      children: <Widget>[
        Positioned(
          left: ringLeft,
          top: ringTop,
          child: IgnorePointer(
            child: Container(
              key: const Key('camera_focus_ring'),
              width: ringSize,
              height: ringSize,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: theme.accent, width: 1.25),
              ),
              alignment: Alignment.center,
              child: Container(
                width: 4,
                height: 4,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.accent,
                ),
              ),
            ),
          ),
        ),
        if (_exposureSupported)
          Positioned(
            left: sliderLeft,
            top: sliderTop,
            width: sliderW,
            height: sliderH,
            child: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.15,
              child: Semantics(
                slider: true,
                label: '曝光补偿 $evLabel EV',
                child: GestureDetector(
                  key: const Key('camera_ev_slider_track'),
                  behavior: HitTestBehavior.opaque,
                  onVerticalDragStart: (_) {
                    _focusTimer?.cancel();
                    setState(() => _draggingExposure = true);
                  },
                  onVerticalDragUpdate: (details) {
                    final double deltaEv =
                        (-details.delta.dy / sliderH) * evRange;
                    unawaited(_applyExposureEv(_exposureEv + deltaEv));
                  },
                  onVerticalDragEnd: (_) {
                    setState(() => _draggingExposure = false);
                    unawaited(_applyExposureEv(_exposureEv, force: true));
                    _scheduleFocusAutoHide(delayMs: 1800);
                  },
                  onVerticalDragCancel: () {
                    setState(() => _draggingExposure = false);
                    _scheduleFocusAutoHide(delayMs: 1800);
                  },
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          evLabel,
                          key: const Key('camera_ev_value_text'),
                          maxLines: 1,
                          softWrap: false,
                          style: ThemeTypography.monoMetaStyle(
                            color: theme.accent,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(height: 3),
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, box) {
                            final double trackH = box.maxHeight;
                            final double sunY =
                                (1.0 - normalizedEv) *
                                math.max(0.0, trackH - 18.0);
                            return Stack(
                              alignment: Alignment.topCenter,
                              children: <Widget>[
                                Positioned.fill(
                                  child: Center(
                                    child: Container(
                                      width: 1.5,
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(99),
                                        color: theme.accent.withValues(
                                          alpha: 0.65,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                Positioned(
                                  top: sunY,
                                  child: Container(
                                    width: 18,
                                    height: 18,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: const Color(0xCC171615),
                                      border: Border.all(
                                        color: theme.accent,
                                        width: 0.9,
                                      ),
                                    ),
                                    alignment: Alignment.center,
                                    child: Icon(
                                      Icons.wb_sunny_outlined,
                                      size: 11,
                                      color: theme.accent,
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildTopControls(
    AdaptivePhotoTheme theme,
    CameraPreviewSession session,
  ) {
    final flashIcon = switch (_flashMode) {
      OverlayCameraService.flashAuto => Icons.flash_auto_rounded,
      OverlayCameraService.flashOn => Icons.flash_on_rounded,
      _ => Icons.flash_off_rounded,
    };
    final AdaptivePhotoTheme darkChromeTheme = theme.isLight
        ? AdaptivePhotoTheme.fallbackDark
        : theme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 10, 6),
      child: Row(
        children: <Widget>[
          GalleryBackButton(
            key: const Key('camera_close_btn'),
            theme: darkChromeTheme,
            enabled: !_capturing,
            translucent: true,
            tooltip: '关闭相机',
            onTap: _popCameraSafely,
          ),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              reverse: true,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (session.hasFlash)
                    _topPillButton(
                      buttonKey: const Key('camera_flash_btn'),
                      icon: flashIcon,
                      label: switch (_flashMode) {
                        OverlayCameraService.flashAuto => '自动',
                        OverlayCameraService.flashOn => '常亮',
                        _ => '关',
                      },
                      active: _flashMode != OverlayCameraService.flashOff,
                      theme: theme,
                      onTap: _capturing ? null : _cycleFlashMode,
                    ),
                  const SizedBox(width: 6),
                  _topPillButton(
                    buttonKey: const Key('camera_timer_btn'),
                    icon: Icons.timer_outlined,
                    label: _timerSeconds > 0 ? '${_timerSeconds}s' : '定时',
                    active: _timerSeconds > 0,
                    theme: theme,
                    onTap: _capturing ? null : _cycleTimerSeconds,
                  ),
                  if (session.hasFront && session.hasBack) ...<Widget>[
                    const SizedBox(width: 6),
                    _topPillButton(
                      buttonKey: const Key('camera_switch_lens_btn'),
                      icon: Icons.cameraswitch_outlined,
                      label: _lensFacing == OverlayCameraService.lensFront
                          ? '前摄'
                          : '后摄',
                      active: false,
                      theme: theme,
                      onTap: (_capturing || _switchingLens)
                          ? null
                          : _switchLens,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOverlayAdjustBar(AdaptivePhotoTheme theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 2),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                '叠影 ${(_overlayOpacity * 100).round()}%',
                style: ThemeTypography.numeralStyle(
                  color: const Color(0xCCFAF8F5),
                  fontSize: 11.5,
                ),
              ),
              Expanded(
                child: Slider(
                  key: const Key('camera_opacity_slider'),
                  value: _overlayOpacity,
                  min: 0.15,
                  max: 0.75,
                  activeColor: theme.accent,
                  inactiveColor: const Color(0x40FFFFFF),
                  onChanged: (v) => setState(() => _overlayOpacity = v),
                ),
              ),
            ],
          ),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: <Widget>[
                _topPillButton(
                  buttonKey: const Key('camera_outline_btn'),
                  icon: Icons.auto_fix_high_outlined,
                  label: _buildingOutline
                      ? '提取中…'
                      : (_useEdgeOutline ? '白轮廓已开' : '白轮廓线稿'),
                  active: _useEdgeOutline,
                  theme: theme,
                  onTap: _buildingOutline ? null : _toggleEdgeOutline,
                ),
                const SizedBox(width: 8),
                _topPillButton(
                  buttonKey: const Key('camera_mirror_btn'),
                  icon: Icons.flip_rounded,
                  label: '水平镜像',
                  active: _mirrorOverlay,
                  theme: theme,
                  onTap: () {
                    V3HapticsBridge.trigger('light_tap');
                    setState(() => _mirrorOverlay = !_mirrorOverlay);
                  },
                ),
                const SizedBox(width: 8),
                _topPillButton(
                  buttonKey: const Key('camera_reset_overlay_btn'),
                  icon: Icons.restart_alt_rounded,
                  label: '复位',
                  active: false,
                  theme: theme,
                  onTap: _resetOverlayTransform,
                ),
                const SizedBox(width: 8),
                _topPillButton(
                  buttonKey: const Key('camera_clear_ref_btn'),
                  icon: Icons.layers_clear_outlined,
                  label: '移除底图',
                  active: false,
                  theme: theme,
                  onTap: () {
                    V3HapticsBridge.trigger('light_tap');
                    setState(() {
                      _referencePhoto = null;
                      _useEdgeOutline = false;
                    });
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPoseDrawer(AdaptivePhotoTheme theme, {bool compact = false}) {
    final poses = couplePosesForCategory(_poseCategory);
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Container(
        key: const Key('camera_pose_drawer'),
        margin: compact
            ? EdgeInsets.zero
            : const EdgeInsets.fromLTRB(12, 8, 12, 2),
        padding: EdgeInsets.fromLTRB(
          10,
          compact ? 8 : 10,
          10,
          compact ? 8 : 10,
        ),
        decoration: BoxDecoration(
          color: const Color(0xE61C1A18),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0x28FFFFFF), width: 0.6),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  _poseCatChip(
                    label: '全部 24',
                    selected: _poseCategory == null,
                    theme: theme,
                    onTap: () => setState(() => _poseCategory = null),
                  ),
                  const SizedBox(width: 6),
                  for (final cat in CouplePoseCategory.values) ...<Widget>[
                    _poseCatChip(
                      label: cat.label,
                      selected: _poseCategory == cat,
                      theme: theme,
                      onTap: () => setState(() => _poseCategory = cat),
                    ),
                    const SizedBox(width: 6),
                  ],
                ],
              ),
            ),
            SizedBox(height: compact ? 6 : 10),
            SizedBox(
              height: compact ? 68 : 82,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: poses.length + 1,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  if (index == 0) {
                    final selected = _selectedPose == null;
                    return GestureDetector(
                      key: const Key('camera_pose_none'),
                      onTap: () {
                        V3HapticsBridge.trigger('light_tap');
                        setState(() => _selectedPose = null);
                      },
                      child: Container(
                        width: 62,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(
                          color: selected
                              ? theme.accent.withValues(alpha: 0.25)
                              : const Color(0x22FFFFFF),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: selected
                                ? theme.accent
                                : const Color(0x28FFFFFF),
                            width: selected ? 1.2 : 0.6,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            const Icon(
                              Icons.block_rounded,
                              size: 18,
                              color: Color(0xCCFAF8F5),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '无姿势',
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.metaStyle(
                                color: const Color(0xEEFAF8F5),
                                fontSize: 10.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }
                  final pose = poses[index - 1];
                  final selected = _selectedPose?.id == pose.id;
                  return GestureDetector(
                    key: ValueKey<String>('camera_pose_item_${pose.id}'),
                    onTap: () {
                      V3HapticsBridge.trigger('light_tap');
                      setState(() => _selectedPose = pose);
                    },
                    child: Container(
                      width: 68,
                      padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
                      decoration: BoxDecoration(
                        color: selected
                            ? theme.accent.withValues(alpha: 0.26)
                            : const Color(0x1EFFFFFF),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: selected
                              ? theme.accent
                              : const Color(0x28FFFFFF),
                          width: selected ? 1.2 : 0.6,
                        ),
                      ),
                      child: Column(
                        children: <Widget>[
                          Expanded(
                            child: CustomPaint(
                              size: Size.infinite,
                              painter: CouplePoseGuidePainter(
                                pose: pose,
                                color: const Color(0xE0FAF8F5),
                                strokeWidth: 1.2,
                              ),
                            ),
                          ),
                          Text(
                            pose.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.metaStyle(
                              color: const Color(0xEEFAF8F5),
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildShutterButton(
    AdaptivePhotoTheme theme, {
    double diameter = 70.0,
  }) {
    return Semantics(
      button: true,
      enabled: !_capturing,
      label: _countdownRemaining > 0 ? '取消倒计时' : '拍摄照片',
      child: SpringPressable(
        key: const Key('camera_shutter_btn'),
        onTap: _capturing ? null : _onShutterPressed,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: Container(
          width: diameter,
          height: diameter,
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: const Color(0xF0FAF8F5), width: 2.5),
          ),
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _capturing
                  ? theme.accent.withValues(alpha: 0.7)
                  : (_countdownRemaining > 0
                        ? theme.dangerColor
                        : const Color(0xFFFAF8F5)),
            ),
            alignment: Alignment.center,
            child: _capturing
                ? SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: theme.onAccent,
                    ),
                  )
                : (_countdownRemaining > 0
                      ? Icon(
                          Icons.stop_rounded,
                          color: theme.onDanger,
                          size: 26,
                        )
                      : null),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomShutterBar(AdaptivePhotoTheme theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          // 选公开旧照作为叠影底图
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: _bottomActionTool(
                buttonKey: const Key('camera_pick_ref_btn'),
                icon: Icons.photo_library_outlined,
                label: _referencePhoto != null ? '换旧照' : '选旧照',
                active: _referencePhoto != null,
                accent: theme.accent,
                onTap: (_capturing || _pickingReference)
                    ? null
                    : _openReferencePhotoPicker,
              ),
            ),
          ),
          // 中心高定快门按钮
          _buildShutterButton(theme),
          // 24 套姿势引导开关
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: _bottomActionTool(
                buttonKey: const Key('camera_pose_toggle_btn'),
                icon: Icons.accessibility_new_rounded,
                label: _selectedPose?.name ?? '24 套姿势',
                active: _poseDrawerOpen || _selectedPose != null,
                accent: theme.accent,
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  setState(() => _poseDrawerOpen = !_poseDrawerOpen);
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _topPillButton({
    required Key buttonKey,
    required IconData icon,
    required String label,
    required bool active,
    required AdaptivePhotoTheme theme,
    required VoidCallback? onTap,
  }) {
    final bool enabled = onTap != null;
    final Color fgColor = active ? theme.onAccent : const Color(0xFFFAF8F5);
    return Semantics(
      button: true,
      enabled: enabled,
      selected: active,
      excludeSemantics: true,
      label: label,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.48,
        child: GestureDetector(
          key: buttonKey,
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: active ? theme.accent : const Color(0x28FFFFFF),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: active ? theme.accent : const Color(0x30FFFFFF),
                width: 0.6,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(icon, size: 15, color: fgColor),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: fgColor,
                      fontSize: 11.5,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _poseCatChip({
    required String label,
    required bool selected,
    required AdaptivePhotoTheme theme,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: () {
        V3HapticsBridge.trigger('light_tap');
        onTap();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
        decoration: BoxDecoration(
          color: selected ? theme.accent : const Color(0x1EFFFFFF),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: ThemeTypography.metaStyle(
            color: selected ? theme.onAccent : const Color(0xFFFAF8F5),
            fontSize: 11,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  Widget _bottomActionTool({
    required Key buttonKey,
    required IconData icon,
    required String label,
    required bool active,
    required Color accent,
    required VoidCallback? onTap,
    bool compact = false,
  }) {
    final bool enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      selected: active,
      excludeSemantics: true,
      label: label,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.48,
        child: SpringPressable(
          key: buttonKey,
          onTap: onTap,
          borderRadius: 14,
          rippleColor: accent,
          child: Container(
            constraints: BoxConstraints(
              minWidth: compact ? 58 : 64,
              maxWidth: compact ? 120 : 112,
            ),
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 8 : 10,
              vertical: compact ? 6 : 8,
            ),
            decoration: BoxDecoration(
              color: active
                  ? accent.withValues(alpha: 0.28)
                  : const Color(0x22FFFFFF),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: active ? accent : const Color(0x2EFFFFFF),
                width: 0.6,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  icon,
                  size: compact ? 18 : 20,
                  color: const Color(0xFFFAF8F5),
                ),
                const SizedBox(height: 3),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: const Color(0xEEFAF8F5),
                    fontSize: compact ? 10.5 : 11,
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

class _LevelIndicatorPill extends StatelessWidget {
  const _LevelIndicatorPill({
    super.key,
    required this.degrees,
    required this.aligned,
    required this.accent,
    required this.onAccent,
  });

  final double degrees;
  final bool aligned;
  final Color accent;
  final Color onAccent;

  @override
  Widget build(BuildContext context) {
    final text = aligned
        ? '水平已对齐'
        : '${degrees >= 0 ? '+' : ''}${degrees.toStringAsFixed(1)}°';
    final Color fgColor = aligned ? onAccent : const Color(0xFFFAF8F5);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3.5),
      decoration: BoxDecoration(
        color: aligned
            ? accent.withValues(alpha: 0.90)
            : const Color(0x88171615),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: aligned ? accent : const Color(0x38FFFFFF),
          width: 0.6,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            aligned ? Icons.check_circle_outline_rounded : Icons.straighten_rounded,
            size: 12.5,
            color: fgColor,
          ),
          const SizedBox(width: 4),
          Text(
            text,
            style: ThemeTypography.numeralStyle(
              color: fgColor,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _PublicReferencePhotoSheet extends StatelessWidget {
  const _PublicReferencePhotoSheet({
    required this.theme,
    required this.entries,
    required this.selectedPhotoId,
  });

  final AdaptivePhotoTheme theme;
  final List<LibraryPhotoEntry> entries;
  final String? selectedPhotoId;

  @override
  Widget build(BuildContext context) {
    final screenH = MediaQuery.sizeOf(context).height;
    final double maxSheetH = math.max(180.0, math.min(500.0, screenH * 0.68));
    final double sheetH = (screenH * 0.62).clamp(180.0, maxSheetH);
    return SizedBox(
      height: sheetH,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 2, 14, 10),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '选择公开相册旧照作为叠影',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (selectedPhotoId != null)
                  TextButton(
                    onPressed: () {
                      if (ModalRoute.of(context)?.isCurrent != true) return;
                      Navigator.of(context).pop(
                        const PhotoItem(
                          id: '__clear_ref__',
                          assetPath: '',
                          timeLabel: '',
                          caption: '',
                          aspectHint: 'square',
                        ),
                      );
                    },
                    child: Text(
                      '清除底图',
                      style: ThemeTypography.metaStyle(
                        color: theme.accent,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Divider(height: 0.6, thickness: 0.6, color: theme.dividerColor),
          Expanded(
            child: entries.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(28),
                    child: Text(
                      '公开相册里还没有照片，可以直接使用 24 套情侣姿势线稿拍摄。',
                      textAlign: TextAlign.center,
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                  )
                : GridView.builder(
                    padding: const EdgeInsets.all(12),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          crossAxisSpacing: 6,
                          mainAxisSpacing: 6,
                        ),
                    itemCount: entries.length,
                    itemBuilder: (context, index) {
                      final photo = entries[index].photo;
                      final selected = photo.id == selectedPhotoId;
                      return GestureDetector(
                        key: ValueKey<String>('camera_ref_item_${photo.id}'),
                        onTap: () {
                          if (ModalRoute.of(context)?.isCurrent != true) return;
                          Navigator.of(context).pop(photo);
                        },
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(10),
                            border: selected
                                ? Border.all(color: theme.accent, width: 2)
                                : Border.all(
                                    color: theme.cardBorderColor,
                                    width: 0.6,
                                  ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Image(
                            image: PhotoImageProviders.thumbnail(
                              photo.assetPath,
                              cacheWidth: 320,
                            ),
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => ColoredBox(
                              color: theme.surfaceSecondary,
                              child: Icon(
                                Icons.photo_outlined,
                                color: theme.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
