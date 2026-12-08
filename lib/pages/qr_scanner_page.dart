import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/haptics_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/spring_pressable.dart';

/// 原生二维码扫描通道常量与轻量桥接客户端。
class QrScannerChannel {
  const QrScannerChannel._();

  static const MethodChannel methodChannel = MethodChannel(
    'couple_photo_prototype/qr_scanner',
  );
  static const EventChannel eventChannel = EventChannel(
    'couple_photo_prototype/qr_scanner_events',
  );
}

/// 打开原生二维码扫描页（支持实时取景扫码、相册选图解码与手动粘贴降级）。
///
/// 识别或手动输入成功后返回原始载荷字符串；用户主动取消返回 `null`。
Future<String?> openQrScannerPage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  String title = '扫描火漆信物二维码',
  String hint = '将对方的火漆配对码或局域网连接码放入取景框',
}) {
  return Navigator.of(context).push<String?>(
    GalleryPageRoute<String?>(
      builder: (_) => QrScannerPage(
        theme: theme,
        title: title,
        hint: hint,
      ),
    ),
  );
}

enum _ScannerStage {
  initializing,
  scanning,
  permissionDenied,
  unavailable,
}

/// 原生二维码扫描全屏页：
/// - 手机竖屏 / 平板竖屏：居中高定方形取景窗 + 呼吸扫描光带 + 底部相册识别与手动输入双入口；
/// - 平板横屏：左右双区自适应布局（左侧居中取景窗，右侧操作说明与快捷入口）；
/// - 权限被拒或桌面测试无原生通道时提供优雅降级卡片，绝不崩溃或溢出。
class QrScannerPage extends StatefulWidget {
  const QrScannerPage({
    super.key,
    required this.theme,
    this.title = '扫描火漆信物二维码',
    this.hint = '将对方的火漆配对码或局域网连接码放入取景框',
    this.methodChannel,
    this.eventChannel,
  });

  final AdaptivePhotoTheme theme;
  final String title;
  final String hint;
  final MethodChannel? methodChannel;
  final EventChannel? eventChannel;

  @override
  State<QrScannerPage> createState() => _QrScannerPageState();
}

class _QrScannerPageState extends State<QrScannerPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late final MethodChannel _methodChannel;
  late final EventChannel _eventChannel;
  late final AnimationController _scanLineCtrl;

  StreamSubscription<dynamic>? _eventSub;
  _ScannerStage _stage = _ScannerStage.initializing;
  int? _textureId;
  double _previewAspectRatio = 3 / 4;
  bool _torchEnabled = false;
  bool _torchSupported = true;
  bool _permanentlyDenied = false;
  bool _pickingImage = false;
  bool _manualSheetOpen = false;
  bool _bootstrapping = false;
  bool _pendingRestart = false;
  bool _pendingRestartResetUiState = false;
  bool _pendingRestartRequestIfNeeded = true;
  bool _completed = false;
  bool _pausedForLifecycle = false;
  bool _pausedForOverlay = false;
  bool _nativeScannerStarted = false;
  int _sessionGen = 0;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _methodChannel = widget.methodChannel ?? QrScannerChannel.methodChannel;
    _eventChannel = widget.eventChannel ?? QrScannerChannel.eventChannel;
    _scanLineCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    );
    unawaited(_bootstrapScanner(resetUiState: false));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = AppMotion.reduceMotionOf(context);
    if (reduceMotion) {
      if (_scanLineCtrl.isAnimating) {
        _scanLineCtrl.stop();
      }
    } else if (!_scanLineCtrl.isAnimating &&
        _stage == _ScannerStage.scanning) {
      _scanLineCtrl.repeat(reverse: true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_completed) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      if ((_stage == _ScannerStage.scanning || _bootstrapping) &&
          !_pausedForLifecycle) {
        _pausedForLifecycle = true;
        _pendingRestart = false;
        _scanLineCtrl.stop();
        unawaited(_stopNativeScanner());
      }
    } else if (state == AppLifecycleState.resumed) {
      if (_pausedForLifecycle) {
        _pausedForLifecycle = false;
        if (!_pausedForOverlay && !_manualSheetOpen && !_pickingImage) {
          unawaited(_bootstrapScanner());
        }
      } else if (_stage == _ScannerStage.permissionDenied &&
          !_pausedForOverlay &&
          !_manualSheetOpen &&
          !_pickingImage) {
        unawaited(_bootstrapScanner(requestIfNeeded: false));
      }
    }
  }

  @override
  void dispose() {
    _sessionGen++;
    WidgetsBinding.instance.removeObserver(this);
    _scanLineCtrl.dispose();
    final sub = _eventSub;
    _eventSub = null;
    if (sub != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
    }
    unawaited(_stopNativeScanner(updateState: false));
    super.dispose();
  }

  ({bool granted, bool canRequest, bool permanentlyDenied}) _parsePermission(
    Object? raw,
  ) {
    if (raw is bool) {
      return (granted: raw, canRequest: !raw, permanentlyDenied: false);
    }
    if (raw is Map) {
      final bool granted =
          raw['granted'] == true || raw['status'] == 'granted';
      final bool rawPermDenied = raw['permanentlyDenied'] == true;
      final bool canRequest = raw['canRequest'] is bool
          ? raw['canRequest'] as bool
          : !rawPermDenied;
      final bool permanentlyDenied =
          !granted && (rawPermDenied || !canRequest);
      return (
        granted: granted,
        canRequest: canRequest,
        permanentlyDenied: permanentlyDenied,
      );
    }
    return (granted: false, canRequest: true, permanentlyDenied: false);
  }

  String? _extractQrPayload(Object? raw) {
    if (raw == null) return null;
    if (raw is String) {
      final trimmed = raw.trim();
      return trimmed.isEmpty ? null : trimmed;
    }
    if (raw is Map) {
      final eventName = raw['event']?.toString() ?? raw['type']?.toString();
      if (eventName != null &&
          eventName.isNotEmpty &&
          eventName != 'qr_detected') {
        return null;
      }
      for (final key in const <String>[
        'rawValue',
        'value',
        'text',
        'payload',
        'data',
        'code',
        'qr',
      ]) {
        final candidate = raw[key];
        if (candidate is String && candidate.trim().isNotEmpty) {
          return candidate.trim();
        }
      }
    }
    return null;
  }

  Future<void> _bootstrapScanner({
    bool resetUiState = true,
    bool requestIfNeeded = true,
  }) async {
    if (!mounted ||
        _completed ||
        _pausedForLifecycle ||
        _pausedForOverlay ||
        _manualSheetOpen ||
        _pickingImage) {
      return;
    }
    if (_bootstrapping) {
      _pendingRestart = true;
      _pendingRestartResetUiState =
          _pendingRestartResetUiState || resetUiState;
      _pendingRestartRequestIfNeeded =
          _pendingRestartRequestIfNeeded || requestIfNeeded;
      return;
    }
    _bootstrapping = true;
    final int gen = ++_sessionGen;
    if (resetUiState) {
      setState(() {
        _stage = _ScannerStage.initializing;
        _statusMessage = null;
      });
    }

    try {
      final checkRaw = await _methodChannel
          .invokeMethod<Object?>('checkPermission')
          .timeout(const Duration(seconds: 3));
      if (!mounted || _completed || gen != _sessionGen) return;
      var perm = _parsePermission(checkRaw);
      if (!perm.granted && requestIfNeeded && perm.canRequest) {
        final reqRaw = await _methodChannel
            .invokeMethod<Object?>('requestPermission')
            .timeout(const Duration(seconds: 45));
        if (!mounted || _completed || gen != _sessionGen) return;
        perm = _parsePermission(reqRaw);
      }
      if (!perm.granted) {
        setState(() {
          _stage = _ScannerStage.permissionDenied;
          _textureId = null;
          _torchEnabled = false;
          _permanentlyDenied = perm.permanentlyDenied;
          _statusMessage = perm.permanentlyDenied
              ? '相机权限已被系统关闭，请前往系统设置开启后点击「重新检测权限」，或使用相册识别 / 手动粘贴'
              : '未获得相机权限，可重新授权，或改用相册识别 / 手动粘贴';
        });
        return;
      }

      _subscribeQrEvents();
      _nativeScannerStarted = true;
      final startRaw = await _methodChannel
          .invokeMethod<Object?>('startScanner')
          .timeout(const Duration(seconds: 8));
      if (!mounted || _completed || gen != _sessionGen) {
        unawaited(_stopNativeScanner(updateState: false));
        return;
      }

      int? textureId;
      double aspect = 3 / 4;
      bool hasTorch = true;
      if (startRaw is int && startRaw >= 0) {
        textureId = startRaw;
      } else if (startRaw is Map) {
        if (startRaw['ok'] == false) {
          unawaited(_stopNativeScanner(updateState: false));
          final String errCode =
              startRaw['error']?.toString().toLowerCase() ?? '';
          final bool isPermErr =
              errCode.contains('permission') || errCode.contains('denied');
          final String rawMsg = startRaw['message']?.toString().trim() ?? '';
          setState(() {
            _nativeScannerStarted = false;
            _textureId = null;
            _torchEnabled = false;
            _stage = isPermErr
                ? _ScannerStage.permissionDenied
                : _ScannerStage.unavailable;
            _statusMessage = rawMsg.isNotEmpty
                ? rawMsg
                : (isPermErr
                      ? '需要相机权限才能扫码，可重新检测权限或改用相册识别 / 手动粘贴'
                      : '当前设备相机暂不可用，可使用相册识别或手动粘贴');
          });
          return;
        }
        final rawTex = startRaw['textureId'];
        if (rawTex is num && rawTex.isFinite && rawTex.toInt() >= 0) {
          textureId = rawTex.toInt();
        }
        final rawW =
            startRaw['displayWidth'] ??
            startRaw['previewWidth'] ??
            startRaw['width'];
        final rawH =
            startRaw['displayHeight'] ??
            startRaw['previewHeight'] ??
            startRaw['height'];
        if (rawW is num &&
            rawH is num &&
            rawW.isFinite &&
            rawH.isFinite &&
            rawW > 0 &&
            rawH > 0) {
          aspect = (rawW.toDouble() / rawH.toDouble()).clamp(0.4, 2.5);
        }
        if (startRaw['hasTorch'] is bool) {
          hasTorch = startRaw['hasTorch'] as bool;
        } else if (startRaw['torchSupported'] is bool) {
          hasTorch = startRaw['torchSupported'] as bool;
        }
      }

      setState(() {
        _textureId = textureId;
        _previewAspectRatio = aspect;
        _torchSupported = hasTorch;
        _torchEnabled = false;
        _permanentlyDenied = false;
        _statusMessage = null;
        _stage = _ScannerStage.scanning;
      });
      if (mounted && !AppMotion.reduceMotionOf(context)) {
        _scanLineCtrl.repeat(reverse: true);
      }
    } on MissingPluginException {
      unawaited(_stopNativeScanner(updateState: false));
      if (!mounted || _completed || gen != _sessionGen) return;
      setState(() {
        _textureId = null;
        _stage = _ScannerStage.unavailable;
        _torchSupported = false;
        _statusMessage = '当前设备未启用原生相机通道，可直接从相册识别二维码或手动粘贴信物码';
      });
    } on TimeoutException {
      unawaited(_stopNativeScanner(updateState: false));
      if (!mounted || _completed) return;
      setState(() {
        _textureId = null;
        _stage = _ScannerStage.unavailable;
        _torchSupported = false;
        _statusMessage = '相机初始化超时，请重试或改用相册识别 / 手动粘贴';
      });
    } on PlatformException catch (error) {
      unawaited(_stopNativeScanner(updateState: false));
      if (!mounted || _completed) return;
      final isDenied =
          error.code.toLowerCase().contains('permission') ||
          error.code.toLowerCase().contains('denied');
      setState(() {
        _textureId = null;
        _stage = isDenied
            ? _ScannerStage.permissionDenied
            : _ScannerStage.unavailable;
        _torchSupported = false;
        _statusMessage =
            (error.message != null && error.message!.trim().isNotEmpty)
            ? error.message!.trim()
            : (isDenied
                  ? '需要相机权限才能扫码，也可以从相册识别或手动粘贴'
                  : '相机启动未成功，可改用相册识别或手动粘贴');
      });
    } catch (_) {
      unawaited(_stopNativeScanner(updateState: false));
      if (!mounted || _completed) return;
      setState(() {
        _textureId = null;
        _stage = _ScannerStage.unavailable;
        _torchSupported = false;
        _statusMessage = '相机暂不可用，可改用相册识别二维码或手动粘贴';
      });
    } finally {
      _bootstrapping = false;
      if (_pendingRestart) {
        final bool nextReset = _pendingRestartResetUiState;
        final bool nextRequest = _pendingRestartRequestIfNeeded;
        _pendingRestart = false;
        _pendingRestartResetUiState = false;
        _pendingRestartRequestIfNeeded = true;
        if (mounted &&
            !_completed &&
            !_pausedForLifecycle &&
            !_pausedForOverlay &&
            !_manualSheetOpen &&
            !_pickingImage) {
          unawaited(
            _bootstrapScanner(
              resetUiState: nextReset,
              requestIfNeeded: nextRequest,
            ),
          );
        }
      }
    }
  }

  void _subscribeQrEvents() {
    final existing = _eventSub;
    if (existing != null) {
      unawaited(existing.cancel().catchError((Object _) {}));
    }
    try {
      _eventSub = _eventChannel.receiveBroadcastStream().listen(
        (dynamic event) {
          if (_completed ||
              _pausedForOverlay ||
              _manualSheetOpen ||
              _pickingImage ||
              !mounted) {
            return;
          }
          if (ModalRoute.of(context)?.isCurrent != true) return;
          final payload = _extractQrPayload(event);
          if (payload != null) {
            _finishWithPayload(payload);
          }
        },
        onError: (Object _) {
          // 桌面/测试环境无 EventChannel 时静默忽略，保障页面零崩溃。
        },
      );
    } catch (_) {
      _eventSub = null;
    }
  }

  Future<void> _stopNativeScanner({
    bool updateState = true,
    bool withTimeout = false,
  }) async {
    _sessionGen++;
    final sub = _eventSub;
    _eventSub = null;
    if (sub != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
    }
    if (updateState && mounted) {
      if (_textureId != null || _torchEnabled) {
        setState(() {
          _textureId = null;
          _torchEnabled = false;
        });
      }
    } else {
      _textureId = null;
      _torchEnabled = false;
    }
    if (!_nativeScannerStarted) return;
    _nativeScannerStarted = false;
    try {
      final Future<Object?> stopFuture = _methodChannel.invokeMethod<Object?>(
        'stopScanner',
      );
      if (withTimeout) {
        await stopFuture.timeout(const Duration(seconds: 3));
      } else {
        await stopFuture;
      }
    } on MissingPluginException {
      // Pure Dart / test environment.
    } on PlatformException {
      // Ignore cleanup errors.
    } catch (_) {}
  }

  void _finishWithPayload(String payload) {
    final clean = payload.trim();
    if (_completed || clean.isEmpty || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _completed = true;
    _scanLineCtrl.stop();
    unawaited(HapticsService.instance.trigger(HapticCue.glassSwitch));
    unawaited(_stopNativeScanner(updateState: false));
    Navigator.of(context).pop(clean);
  }

  Future<void> _toggleTorch() async {
    if (_stage != _ScannerStage.scanning || !_torchSupported) return;
    final next = !_torchEnabled;
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    try {
      final res = await _methodChannel
          .invokeMethod<Object?>(
            'setTorch',
            <String, Object?>{'enabled': next},
          )
          .timeout(const Duration(seconds: 3));
      if (!mounted) return;
      final bool applied = switch (res) {
        bool value => value,
        Map map when map['enabled'] is bool => map['enabled'] as bool,
        _ => next,
      };
      setState(() => _torchEnabled = applied);
    } on MissingPluginException {
      if (!mounted) return;
      setState(() => _torchSupported = false);
    } on TimeoutException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '手电筒响应超时，请稍后再试',
        theme: widget.theme,
        icon: Icons.flashlight_off_rounded,
      );
    } on PlatformException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '当前设备不支持手电筒补光',
        theme: widget.theme,
        icon: Icons.flashlight_off_rounded,
      );
    }
  }

  Future<void> _pickAndDecodeFromGallery() async {
    if (_pickingImage || _manualSheetOpen || _completed) return;
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    final bool wasScanning = _stage == _ScannerStage.scanning;
    setState(() => _pickingImage = true);
    if (wasScanning) {
      _pausedForOverlay = true;
      _scanLineCtrl.stop();
      await _stopNativeScanner(withTimeout: true);
      if (!mounted || _completed) return;
    }
    try {
      final raw = await _methodChannel
          .invokeMethod<Object?>('pickAndDecodeQrImage')
          .timeout(const Duration(seconds: 90));
      if (!mounted || _completed) return;

      String? payload = _extractQrPayload(raw);
      String? nativeErrorMessage;
      if (payload == null && raw is Map) {
        final cancelled =
            raw['cancelled'] == true || raw['status'] == 'cancelled';
        if (cancelled) return;
        final rawMsg = raw['message']?.toString().trim();
        if (rawMsg != null && rawMsg.isNotEmpty) {
          nativeErrorMessage = rawMsg;
        }
        final String? imagePath =
            raw['path']?.toString() ?? raw['imagePath']?.toString();
        if (imagePath != null && imagePath.trim().isNotEmpty) {
          final decodedRaw = await _methodChannel
              .invokeMethod<Object?>(
                'decodeQrFromImagePath',
                <String, Object?>{'path': imagePath.trim()},
              )
              .timeout(const Duration(seconds: 15));
          if (!mounted || _completed) return;
          payload = _extractQrPayload(decodedRaw);
          if (payload == null && decodedRaw is Map) {
            final decodeMsg = decodedRaw['message']?.toString().trim();
            if (decodeMsg != null && decodeMsg.isNotEmpty) {
              nativeErrorMessage = decodeMsg;
            }
          }
        }
      }

      if (payload != null) {
        _pausedForOverlay = false;
        _finishWithPayload(payload);
        return;
      }

      GlassToast.show(
        context,
        nativeErrorMessage ?? '所选图片中未识别到有效二维码，可尝试更清晰的截图或手动粘贴',
        theme: widget.theme,
        icon: Icons.qr_code_2_rounded,
      );
    } on MissingPluginException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '当前环境暂不支持相册扫码，请使用「手动粘贴/输入」',
        theme: widget.theme,
        icon: Icons.content_paste_rounded,
      );
    } on TimeoutException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '图片二维码识别超时，请重试或手动粘贴',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } on PlatformException catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        (error.message != null && error.message!.trim().isNotEmpty)
            ? error.message!.trim()
            : '图片二维码识别失败，请重试或手动粘贴',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      final bool shouldResume =
          wasScanning && _pausedForOverlay && !_completed && mounted;
      _pausedForOverlay = false;
      if (mounted) {
        setState(() => _pickingImage = false);
      }
      if (shouldResume) {
        unawaited(_bootstrapScanner(resetUiState: false));
      }
    }
  }

  Future<void> _openManualPasteSheet() async {
    if (_completed || _manualSheetOpen || _pickingImage) return;
    _manualSheetOpen = true;
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    final bool wasScanning = _stage == _ScannerStage.scanning;
    if (wasScanning) {
      _pausedForOverlay = true;
      _scanLineCtrl.stop();
      await _stopNativeScanner(withTimeout: true);
      if (!mounted || _completed) {
        _manualSheetOpen = false;
        _pausedForOverlay = false;
        return;
      }
    }
    String? entered;
    try {
      entered = await showGalleryModalSheet<String>(
        context: context,
        theme: widget.theme,
        title: '手动粘贴信物码 / 连接码',
        subtitle: '支持直接粘贴火漆配对码、局域网连接码或完整二维码内容',
        presentation: GallerySheetPresentation.dialog,
        maxHeightFactor: 0.72,
        builder: (sheetCtx) => _ManualQrPayloadInputBody(theme: widget.theme),
      );
    } finally {
      _manualSheetOpen = false;
    }
    if (!mounted || _completed) {
      _pausedForOverlay = false;
      return;
    }
    if (entered != null && entered.trim().isNotEmpty) {
      _pausedForOverlay = false;
      _finishWithPayload(entered.trim());
      return;
    }
    if (wasScanning && _pausedForOverlay) {
      _pausedForOverlay = false;
      unawaited(_bootstrapScanner(resetUiState: false));
    } else {
      _pausedForOverlay = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final spec = AppWindowSpec.of(context);
    final bool useSplit = spec.useCompactSplit;
    final bool compactPhone = spec.width <= 345;
    final EdgeInsets mediaPadding = MediaQuery.paddingOf(context);
    final double safeTop = mediaPadding.top;
    final double safeBottom = mediaPadding.bottom;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarBrightness: Brightness.dark,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarColor: Color(0xFF121110),
        systemNavigationBarIconBrightness: Brightness.light,
      ),
      child: Scaffold(
        key: const Key('qr_scanner_page'),
        backgroundColor: const Color(0xFF121110),
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            // 1. 底层实时相机预览纹理或深色暗室质感背景
            _buildCameraBackdrop(),
            // 1.5 柔和暗角 Scrim，提升高光环境下取景框与控件辨识度
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment.center,
                    radius: 0.92,
                    colors: <Color>[
                      Colors.black.withValues(alpha: 0.06),
                      Colors.black.withValues(alpha: 0.36),
                      Colors.black.withValues(alpha: 0.58),
                    ],
                    stops: const <double>[0.36, 0.78, 1.0],
                  ),
                ),
              ),
            ),
            // 2. 自适应取景器与控制层
            SafeArea(
              child: useSplit
                  ? _buildSplitLandscapeBody(theme, spec)
                  : _buildPortraitBody(
                      theme,
                      spec,
                      compact: compactPhone,
                      safeTop: safeTop,
                      safeBottom: safeBottom,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCameraBackdrop() {
    if (_stage == _ScannerStage.scanning && _textureId != null) {
      return Positioned.fill(
        child: ColoredBox(
          color: Colors.black,
          child: FittedBox(
            fit: BoxFit.cover,
            clipBehavior: Clip.hardEdge,
            child: SizedBox(
              width: 1000,
              height: 1000 / _previewAspectRatio,
              child: Texture(textureId: _textureId!),
            ),
          ),
        ),
      );
    }

    return const DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Color(0xFF1A1816),
            Color(0xFF121110),
            Color(0xFF0E0D0C),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(
    AdaptivePhotoTheme theme, {
    required bool compact,
    bool compactHeight = false,
    bool showTitle = true,
  }) {
    final bool canToggleTorch =
        _stage == _ScannerStage.scanning && _torchSupported;
    final AdaptivePhotoTheme darkChromeTheme = theme.isLight
        ? AdaptivePhotoTheme(
            surfacePrimary: AdaptivePhotoTheme.fallbackDark.surfacePrimary,
            surfaceSecondary: AdaptivePhotoTheme.fallbackDark.surfaceSecondary,
            accent: theme.accent,
            isLight: false,
            lightFactor: 0.0,
            themePack: AdaptivePhotoTheme.fallbackDark.themePack,
          )
        : theme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        compact ? 8 : 12,
        compactHeight ? 2 : 6,
        compact ? 8 : 12,
        compactHeight ? 2 : 6,
      ),
      child: Row(
        children: <Widget>[
          GalleryBackButton(
            key: const Key('qr_scanner_back_btn'),
            theme: darkChromeTheme,
            translucent: true,
            onTap: () {
              if (ModalRoute.of(context)?.isCurrent == true) {
                Navigator.of(context).maybePop();
              }
            },
          ),
          const SizedBox(width: 6),
          Expanded(
            child: showTitle
                ? Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: const Color(0xFFF6F1EA),
                      fontSize: compact ? 15.5 : 16.8,
                      fontWeight: FontWeight.w600,
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          const SizedBox(width: 6),
          if (canToggleTorch)
            Semantics(
              button: true,
              toggled: _torchEnabled,
              label: _torchEnabled ? '关闭手电筒' : '开启手电筒',
              child: SpringPressable(
                key: const Key('qr_scanner_torch_btn'),
                onTap: _toggleTorch,
                borderRadius: 999,
                rippleColor: theme.accent,
                child: SizedBox(
                  width: 48,
                  height: 48,
                  child: Center(
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _torchEnabled
                            ? theme.accent.withValues(alpha: 0.28)
                            : Colors.white.withValues(alpha: 0.12),
                        border: Border.all(
                          color: _torchEnabled
                              ? theme.accent
                              : Colors.white.withValues(alpha: 0.18),
                          width: 0.7,
                        ),
                      ),
                      child: Icon(
                        _torchEnabled
                            ? Icons.flashlight_on_rounded
                            : Icons.flashlight_off_rounded,
                        size: 18,
                        color: _torchEnabled
                            ? const Color(0xFFFFE5B8)
                            : const Color(0xFFF6F1EA),
                      ),
                    ),
                  ),
                ),
              ),
            )
          else
            const SizedBox(width: 48, height: 48),
        ],
      ),
    );
  }

  Widget _buildPortraitBody(
    AdaptivePhotoTheme theme,
    AppWindowSpec spec, {
    required bool compact,
    required double safeTop,
    required double safeBottom,
  }) {
    final double usableH = math.max(
      180.0,
      spec.height - safeTop - safeBottom - 160.0,
    );
    final double frameSize = math.min(
      spec.width * (compact ? 0.74 : 0.68),
      usableH * 0.62,
    ).clamp(140.0, 280.0);
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final bool externalFallbackDetails =
        _stage != _ScannerStage.scanning &&
        _stage != _ScannerStage.initializing &&
        (frameSize < 210.0 || textScale >= 1.35 || spec.isCompactHeight);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildTopBar(
          theme,
          compact: compact,
          compactHeight: spec.isCompactHeight,
        ),
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 16 : 24,
                vertical: 10,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  _buildScannerViewfinderBox(
                    theme: theme,
                    frameSize: frameSize,
                    compactFallback: externalFallbackDetails,
                  ),
                  if (externalFallbackDetails) ...<Widget>[
                    const SizedBox(height: 12),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 360),
                      child: _buildStatusNoticeChip(
                        _statusMessage ?? '相机暂不可用，可使用下方相册识别或手动粘贴',
                        messageKey: const Key('qr_scanner_fallback_message'),
                      ),
                    ),
                    const SizedBox(height: 10),
                    _buildFallbackRetryButton(theme),
                  ],
                  const SizedBox(height: 14),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 320),
                    child: Text(
                      widget.hint,
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: const Color(0xFFD6CFC6),
                        fontSize: compact ? 12.2 : 13.0,
                        height: 1.45,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(
            compact ? 14 : 20,
            8,
            compact ? 14 : 20,
            16,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: _buildActionButtonsRow(theme, compact: compact),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSplitLandscapeBody(
    AdaptivePhotoTheme theme,
    AppWindowSpec spec,
  ) {
    final bool compactH = spec.isCompactHeight;
    final double hPad = compactH ? 16.0 : 32.0;
    final double gap = compactH ? 20.0 : 36.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildTopBar(
          theme,
          compact: compactH,
          compactHeight: compactH,
          showTitle: false,
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final double availW = math.max(
                140.0,
                math.min(constraints.maxWidth, 960.0) - hPad * 2,
              );
              final double availH = math.max(
                140.0,
                constraints.maxHeight - (compactH ? 12.0 : 28.0),
              );
              final double leftPaneW = math.max(
                140.0,
                (availW - gap) * (5.0 / 9.0),
              );
              final double baseFrame =
                  (math.min(availW, availH) * 0.68).clamp(140.0, 280.0);
              final double frameSize = math
                  .min(
                    baseFrame,
                    math.max(140.0, math.min(leftPaneW - 4.0, availH - 4.0)),
                  )
                  .clamp(140.0, 280.0);

              return Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 960),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      hPad,
                      compactH ? 2 : 4,
                      hPad,
                      compactH ? 10 : 24,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: <Widget>[
                        Expanded(
                          flex: 5,
                          child: Center(
                            child: SingleChildScrollView(
                              physics: const BouncingScrollPhysics(),
                              child: Center(
                                child: _buildScannerViewfinderBox(
                                  theme: theme,
                                  frameSize: frameSize,
                                  compactFallback: true,
                                ),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(width: gap),
                        Expanded(
                          flex: 4,
                          child: SingleChildScrollView(
                            physics: const BouncingScrollPhysics(),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                Text(
                                  widget.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.sectionHeadingStyle(
                                    color: const Color(0xFFF6F1EA),
                                    fontSize: compactH ? 17.5 : 21.0,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                SizedBox(height: compactH ? 6 : 10),
                                Text(
                                  widget.hint,
                                  maxLines: compactH ? 3 : 4,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.bodyStyle(
                                    color: const Color(0xFFCBC3B8),
                                    fontSize: compactH ? 12.4 : 13.8,
                                    height: compactH ? 1.4 : 1.55,
                                  ),
                                ),
                                if (_stage == _ScannerStage.permissionDenied ||
                                    _stage ==
                                        _ScannerStage.unavailable) ...<Widget>[
                                  SizedBox(height: compactH ? 8 : 14),
                                  _buildStatusNoticeChip(
                                    _statusMessage ??
                                        '相机暂不可用，可使用下方相册识别或手动粘贴',
                                    messageKey: const Key(
                                      'qr_scanner_fallback_message',
                                    ),
                                  ),
                                  SizedBox(height: compactH ? 8 : 12),
                                  _buildFallbackRetryButton(
                                    theme,
                                    compactHeight: compactH,
                                  ),
                                ],
                                SizedBox(height: compactH ? 12 : 24),
                                _buildActionPillButton(
                                  buttonKey: const Key(
                                    'qr_scanner_gallery_btn',
                                  ),
                                  icon: Icons.photo_library_outlined,
                                  label: _pickingImage
                                      ? '正在识别图片…'
                                      : '从相册识别二维码',
                                  primary: true,
                                  theme: theme,
                                  compactHeight: compactH,
                                  onTap: _pickingImage
                                      ? null
                                      : _pickAndDecodeFromGallery,
                                ),
                                SizedBox(height: compactH ? 8 : 12),
                                _buildActionPillButton(
                                  buttonKey: const Key('qr_scanner_manual_btn'),
                                  icon: Icons.content_paste_rounded,
                                  label: '手动粘贴 / 输入',
                                  primary: false,
                                  theme: theme,
                                  compactHeight: compactH,
                                  onTap: (_pickingImage || _manualSheetOpen)
                                      ? null
                                      : _openManualPasteSheet,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildFallbackRetryButton(
    AdaptivePhotoTheme theme, {
    bool compactHeight = false,
  }) {
    final Color frameAccent = theme.accent;
    final bool isPerm = _stage == _ScannerStage.permissionDenied;
    final String label = isPerm
        ? (_permanentlyDenied ? '重新检测权限' : '重新授予相机权限')
        : '重试启动相机';
    final Key buttonKey = isPerm
        ? const Key('qr_scanner_retry_permission_btn')
        : const Key('qr_scanner_retry_camera_btn');
    return Semantics(
      button: true,
      enabled: !_pickingImage,
      label: label,
      child: SpringPressable(
        key: buttonKey,
        onTap: _pickingImage
            ? null
            : () => unawaited(
                _bootstrapScanner(
                  requestIfNeeded: isPerm ? !_permanentlyDenied : true,
                ),
              ),
        borderRadius: 999,
        rippleColor: frameAccent,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: EdgeInsets.symmetric(
            horizontal: 16,
            vertical: compactHeight ? 8 : 10,
          ),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: frameAccent.withValues(alpha: _pickingImage ? 0.12 : 0.22),
            border: Border.all(
              color: frameAccent.withValues(alpha: _pickingImage ? 0.35 : 0.7),
              width: 0.7,
            ),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.metaStyle(
              color: const Color(0xFFF6F1EA).withValues(
                alpha: _pickingImage ? 0.5 : 1.0,
              ),
              fontSize: 12.2,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildScannerViewfinderBox({
    required AdaptivePhotoTheme theme,
    required double frameSize,
    bool compactFallback = false,
  }) {
    final bool scanning = _stage == _ScannerStage.scanning;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Color frameAccent = theme.accent;

    return SizedBox(
      key: const Key('qr_scanner_viewfinder'),
      width: frameSize,
      height: frameSize,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // 内部半透明玻璃边框与四角精装拐角
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(22),
              color: scanning
                  ? Colors.transparent
                  : Colors.white.withValues(alpha: 0.05),
              border: Border.all(
                color: Colors.white.withValues(alpha: scanning ? 0.22 : 0.14),
                width: 0.8,
              ),
            ),
          ),
          CustomPaint(
            painter: _ScannerCornerFramePainter(
              cornerColor: frameAccent,
              cornerRadius: 22,
            ),
          ),
          if (scanning && !reduceMotion)
            ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: AnimatedBuilder(
                animation: _scanLineCtrl,
                builder: (context, _) {
                  final double t = Curves.easeInOutSine.transform(
                    _scanLineCtrl.value,
                  );
                  final double top = 16.0 + math.max(0.0, frameSize - 36.0) * t;
                  return Stack(
                    children: <Widget>[
                      Positioned(
                        left: 16,
                        right: 16,
                        top: top,
                        child: Container(
                          height: 2.2,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(99),
                            gradient: LinearGradient(
                              colors: <Color>[
                                frameAccent.withValues(alpha: 0.0),
                                frameAccent.withValues(alpha: 0.92),
                                frameAccent.withValues(alpha: 0.0),
                              ],
                            ),
                            boxShadow: <BoxShadow>[
                              BoxShadow(
                                color: frameAccent.withValues(alpha: 0.45),
                                blurRadius: 10,
                                spreadRadius: 1,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          if (!scanning)
            Padding(
              padding: EdgeInsets.all(frameSize < 180.0 ? 12.0 : 20.0),
              child: Center(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      if (_stage == _ScannerStage.initializing) ...<Widget>[
                        SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: frameAccent,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '正在准备取景器…',
                          textAlign: TextAlign.center,
                          style: ThemeTypography.metaStyle(
                            color: const Color(0xFFD6CFC6),
                            fontSize: 12.5,
                          ),
                        ),
                      ] else if (compactFallback) ...<Widget>[
                        Icon(
                          _stage == _ScannerStage.permissionDenied
                              ? Icons.no_photography_outlined
                              : Icons.qr_code_scanner_rounded,
                          size: 28,
                          color: const Color(0xFFD6CFC6).withValues(alpha: 0.85),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _stage == _ScannerStage.permissionDenied
                              ? '需要相机权限'
                              : '相机暂不可用',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: ThemeTypography.metaStyle(
                            color: const Color(0xFFD6CFC6),
                            fontSize: 12.2,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ] else ...<Widget>[
                        Icon(
                          _stage == _ScannerStage.permissionDenied
                              ? Icons.no_photography_outlined
                              : Icons.qr_code_scanner_rounded,
                          size: 32,
                          color: const Color(0xFFD6CFC6).withValues(alpha: 0.8),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          key: const Key('qr_scanner_fallback_message'),
                          _statusMessage ??
                              '相机暂不可用，可使用下方相册识别或手动粘贴',
                          textAlign: TextAlign.center,
                          style: ThemeTypography.metaStyle(
                            color: const Color(0xFFD6CFC6),
                            fontSize: 12.2,
                            height: 1.45,
                          ),
                        ),
                        if (_stage == _ScannerStage.permissionDenied ||
                            _stage == _ScannerStage.unavailable) ...<Widget>[
                          const SizedBox(height: 12),
                          _buildFallbackRetryButton(theme),
                        ],
                      ],
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildStatusNoticeChip(String message, {Key? messageKey}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.14),
          width: 0.6,
        ),
      ),
      child: Text(
        message,
        key: messageKey,
        style: ThemeTypography.metaStyle(
          color: const Color(0xFFD6CFC6),
          fontSize: 12.0,
          height: 1.4,
        ),
      ),
    );
  }

  Widget _buildActionButtonsRow(
    AdaptivePhotoTheme theme, {
    required bool compact,
  }) {
    return Row(
      children: <Widget>[
        Expanded(
          child: _buildActionPillButton(
            buttonKey: const Key('qr_scanner_gallery_btn'),
            icon: Icons.photo_library_outlined,
            label: _pickingImage
                ? '识别中…'
                : (compact ? '相册识别' : '从相册识别二维码'),
            primary: true,
            theme: theme,
            onTap: _pickingImage ? null : _pickAndDecodeFromGallery,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _buildActionPillButton(
            buttonKey: const Key('qr_scanner_manual_btn'),
            icon: Icons.content_paste_rounded,
            label: compact ? '手动粘贴' : '手动粘贴/输入',
            primary: false,
            theme: theme,
            onTap: (_pickingImage || _manualSheetOpen)
                ? null
                : _openManualPasteSheet,
          ),
        ),
      ],
    );
  }

  Widget _buildActionPillButton({
    required Key buttonKey,
    required IconData icon,
    required String label,
    required bool primary,
    required AdaptivePhotoTheme theme,
    required VoidCallback? onTap,
    bool compactHeight = false,
  }) {
    final bool enabled = onTap != null;
    final Color fgColor = (primary ? theme.onAccent : const Color(0xFFF6F1EA))
        .withValues(alpha: enabled ? 1.0 : 0.48);
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: SpringPressable(
        key: buttonKey,
        onTap: onTap,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: Container(
          constraints: BoxConstraints(minHeight: compactHeight ? 44 : 46),
          padding: EdgeInsets.symmetric(
            horizontal: 14,
            vertical: compactHeight ? 9 : 11,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: primary
                ? theme.accent.withValues(alpha: enabled ? 1.0 : 0.45)
                : Colors.white.withValues(alpha: enabled ? 0.12 : 0.06),
            border: primary
                ? null
                : Border.all(
                    color: Colors.white.withValues(
                      alpha: enabled ? 0.20 : 0.10,
                    ),
                    width: 0.6,
                  ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(icon, size: 17, color: fgColor),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: fgColor,
                    fontSize: 13.0,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ScannerCornerFramePainter extends CustomPainter {
  const _ScannerCornerFramePainter({
    required this.cornerColor,
    required this.cornerRadius,
  });

  final Color cornerColor;
  final double cornerRadius;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final Paint paint = Paint()
      ..color = cornerColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.0
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    const double leg = 24.0;
    final double r = cornerRadius;
    final double w = size.width;
    final double h = size.height;

    // 左上
    canvas.drawPath(
      Path()
        ..moveTo(0, r + leg)
        ..lineTo(0, r)
        ..arcToPoint(Offset(r, 0), radius: Radius.circular(r))
        ..lineTo(r + leg, 0),
      paint,
    );
    // 右上
    canvas.drawPath(
      Path()
        ..moveTo(w - r - leg, 0)
        ..lineTo(w - r, 0)
        ..arcToPoint(Offset(w, r), radius: Radius.circular(r))
        ..lineTo(w, r + leg),
      paint,
    );
    // 右下
    canvas.drawPath(
      Path()
        ..moveTo(w, h - r - leg)
        ..lineTo(w, h - r)
        ..arcToPoint(Offset(w - r, h), radius: Radius.circular(r))
        ..lineTo(w - r - leg, h),
      paint,
    );
    // 左下
    canvas.drawPath(
      Path()
        ..moveTo(r + leg, h)
        ..lineTo(r, h)
        ..arcToPoint(Offset(0, h - r), radius: Radius.circular(r))
        ..lineTo(0, h - r - leg),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _ScannerCornerFramePainter oldDelegate) {
    return oldDelegate.cornerColor != cornerColor ||
        oldDelegate.cornerRadius != cornerRadius;
  }
}

class _ManualQrPayloadInputBody extends StatefulWidget {
  const _ManualQrPayloadInputBody({required this.theme});

  final AdaptivePhotoTheme theme;

  @override
  State<_ManualQrPayloadInputBody> createState() =>
      _ManualQrPayloadInputBodyState();
}

class _ManualQrPayloadInputBodyState extends State<_ManualQrPayloadInputBody> {
  final TextEditingController _ctrl = TextEditingController();
  String? _errorText;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _pasteFromClipboard() async {
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim() ?? '';
      if (!mounted) return;
      if (text.isEmpty) {
        setState(() => _errorText = '剪贴板里还没有文本内容');
        return;
      }
      _ctrl.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      setState(() => _errorText = null);
    } catch (_) {
      if (mounted) {
        setState(() => _errorText = '无法读取剪贴板，请直接粘贴输入');
      }
    }
  }

  void _confirm() {
    final clean = _ctrl.text.trim();
    if (clean.isEmpty) {
      setState(() => _errorText = '请先输入或粘贴二维码文本内容');
      return;
    }
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop(clean);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
      context,
    );
    final Widget content = SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            decoration: BoxDecoration(
              color: theme.surfaceSecondary.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: theme.cardBorderColor,
                width: 0.6,
              ),
            ),
            child: TextField(
              key: const Key('qr_scanner_manual_input'),
              controller: _ctrl,
              minLines: 3,
              maxLines: 6,
              maxLength: 4096,
              autocorrect: false,
              enableSuggestions: false,
              buildCounter:
                  (
                    _, {
                    required int currentLength,
                    required bool isFocused,
                    required int? maxLength,
                  }) => null,
              style: ThemeTypography.monoMetaStyle(
                color: theme.textPrimary,
                fontSize: 12.8,
              ),
              cursorColor: theme.accent,
              onChanged: (_) {
                if (_errorText != null) {
                  setState(() => _errorText = null);
                }
              },
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                hintText: '粘贴伴侣发来的邀请码或连接口令',
                hintStyle: ThemeTypography.metaStyle(
                  color: theme.textSecondary.withValues(alpha: 0.7),
                  fontSize: 12.5,
                ),
              ),
            ),
          ),
          if (_errorText != null) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              _errorText!,
              style: ThemeTypography.metaStyle(
                color: theme.dangerColor,
                fontSize: 12.0,
              ),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: <Widget>[
              Expanded(
                child: Semantics(
                  button: true,
                  label: '粘贴剪贴板',
                  child: SpringPressable(
                    key: const Key('qr_scanner_paste_clipboard_btn'),
                    onTap: _pasteFromClipboard,
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 11,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.surfaceSecondary,
                        border: Border.all(
                          color: theme.cardBorderColor,
                          width: 0.6,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        '粘贴剪贴板',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.bodyStyle(
                          color: theme.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Semantics(
                  button: true,
                  label: '确认使用',
                  child: SpringPressable(
                    key: const Key('qr_scanner_manual_confirm_btn'),
                    onTap: _confirm,
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 11,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.controlActiveBg,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        '确认使用',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.bodyStyle(
                          color: theme.controlActiveFg,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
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
    );
    if (isDesktopModal) {
      return content;
    }
    return KeyboardAwareSheetWrapper(
      theme: theme,
      child: content,
    );
  }
}
