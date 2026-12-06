import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'diagnostic_log_service.dart';
import 'media_import_service.dart';

/// 相机权限查询/请求结果。
@immutable
class CameraPermissionResult {
  const CameraPermissionResult({
    required this.granted,
    this.permanentlyDenied = false,
  });

  static const CameraPermissionResult denied = CameraPermissionResult(
    granted: false,
  );

  final bool granted;
  final bool permanentlyDenied;

  factory CameraPermissionResult.fromRaw(Object? raw) {
    if (raw is bool) {
      return CameraPermissionResult(granted: raw);
    }
    if (raw is! Map) return denied;
    return CameraPermissionResult(
      granted: raw['granted'] == true,
      permanentlyDenied: raw['permanentlyDenied'] == true,
    );
  }
}

/// CameraX 零拷贝纹理会话元数据（含硬件旋转托管标志、传感器/显示方向与前摄镜像信息）。
@immutable
class CameraPreviewSession {
  const CameraPreviewSession({
    required this.textureId,
    required this.previewWidth,
    required this.previewHeight,
    required this.rotationDegrees,
    required this.isFrontMirror,
    this.handlesCropAndRotation = true,
    this.sensorOrientation = 90,
    this.displayRotation = 0,
    this.hasFront = true,
    this.hasBack = true,
    this.hasFlash = false,
    this.minZoom = 1.0,
    this.maxZoom = 4.0,
  });

  final int textureId;
  final int previewWidth;
  final int previewHeight;
  final int rotationDegrees;
  final bool isFrontMirror;
  final bool handlesCropAndRotation;
  final int sensorOrientation;
  final int displayRotation;
  final bool hasFront;
  final bool hasBack;
  final bool hasFlash;
  final double minZoom;
  final double maxZoom;

  CameraPreviewSession copyWith({
    int? previewWidth,
    int? previewHeight,
    int? rotationDegrees,
    bool? isFrontMirror,
    bool? handlesCropAndRotation,
    int? sensorOrientation,
    int? displayRotation,
  }) {
    return CameraPreviewSession(
      textureId: textureId,
      previewWidth: previewWidth ?? this.previewWidth,
      previewHeight: previewHeight ?? this.previewHeight,
      rotationDegrees: rotationDegrees ?? this.rotationDegrees,
      isFrontMirror: isFrontMirror ?? this.isFrontMirror,
      handlesCropAndRotation:
          handlesCropAndRotation ?? this.handlesCropAndRotation,
      sensorOrientation: sensorOrientation ?? this.sensorOrientation,
      displayRotation: displayRotation ?? this.displayRotation,
      hasFront: hasFront,
      hasBack: hasBack,
      hasFlash: hasFlash,
      minZoom: minZoom,
      maxZoom: maxZoom,
    );
  }

  static CameraPreviewSession? fromRaw(Object? raw) {
    if (raw is! Map) return null;
    final rawTex = raw['textureId'];
    if (rawTex is! num || !rawTex.isFinite) return null;
    final textureId = rawTex.toInt();
    if (textureId < 0) return null;
    final width = _safeInt(raw['previewWidth'], fallback: 1080, min: 1);
    final height = _safeInt(raw['previewHeight'], fallback: 1440, min: 1);
    final rotation = _safeInt(raw['rotationDegrees'], fallback: 0);
    final handlesCropAndRotation = raw['handlesCropAndRotation'] is bool
        ? raw['handlesCropAndRotation'] as bool
        : true;
    final sensorOrientation = _safeInt(
      raw['sensorOrientation'],
      fallback: rotation,
    );
    final displayRotation = _safeInt(raw['displayRotation'], fallback: 0);
    final minZoom = _safeDouble(raw['minZoom'], fallback: 1.0, min: 0.5);
    final maxZoom = _safeDouble(
      raw['maxZoom'],
      fallback: 4.0,
      min: minZoom,
    );
    return CameraPreviewSession(
      textureId: textureId,
      previewWidth: width,
      previewHeight: height,
      rotationDegrees: rotation,
      isFrontMirror: raw['isFrontMirror'] == true,
      handlesCropAndRotation: handlesCropAndRotation,
      sensorOrientation: sensorOrientation,
      displayRotation: displayRotation,
      hasFront: raw['hasFront'] is bool ? raw['hasFront'] as bool : true,
      hasBack: raw['hasBack'] is bool ? raw['hasBack'] as bool : true,
      hasFlash: raw['hasFlash'] == true,
      minZoom: minZoom,
      maxZoom: maxZoom,
    );
  }
}

/// 相机纹理展示几何计算结果，杜绝在硬件已转正纹理上二次 `RotatedBox` 旋转与反向拉伸。
@immutable
class CameraPreviewGeometry {
  const CameraPreviewGeometry({
    required this.textureWidth,
    required this.textureHeight,
    required this.compensationQuarterTurns,
    required this.applyDartFrontMirror,
  });

  /// 传给内层 `Texture` 盒子的逻辑宽高（已保证与未旋转/已转正内容纵横比一致）。
  final double textureWidth;
  final double textureHeight;

  /// 仅当 `!handlesCropAndRotation` 时非 0；硬件已转正时恒为 0。
  final int compensationQuarterTurns;

  /// 仅当 `!handlesCropAndRotation && isFrontMirror` 时需要 Dart 侧镜像。
  final bool applyDartFrontMirror;

  static CameraPreviewGeometry resolve(CameraPreviewSession session) {
    final rawW = (session.previewWidth > 0 ? session.previewWidth : 1080)
        .toDouble();
    final rawH = (session.previewHeight > 0 ? session.previewHeight : 1440)
        .toDouble();
    final normalizedDeg = ((session.rotationDegrees % 360) + 360) % 360;
    final rawTurns = (normalizedDeg ~/ 90) % 4;
    final isOddRotation = rawTurns.isOdd;

    if (session.handlesCropAndRotation) {
      // SurfaceProducer / SurfaceTexture 已由系统硬件矩阵自动旋转与镜像：
      // 严禁再包 RotatedBox，也严禁在已为竖屏的尺寸上错误互换宽高。
      final shouldSwapForPortraitDisplay = isOddRotation && rawW > rawH;
      return CameraPreviewGeometry(
        textureWidth: shouldSwapForPortraitDisplay ? rawH : rawW,
        textureHeight: shouldSwapForPortraitDisplay ? rawW : rawH,
        compensationQuarterTurns: 0,
        applyDartFrontMirror: false,
      );
    }

    // 后端声明不处理裁剪与旋转时，Texture 内部保持原始 buffer 比例，由外层 RotatedBox 旋转补偿。
    return CameraPreviewGeometry(
      textureWidth: rawW,
      textureHeight: rawH,
      compensationQuarterTurns: rawTurns,
      applyDartFrontMirror: session.isFrontMirror,
    );
  }
}

/// 原生 `SurfaceRequest.setTransformationInfoListener` 实时推送的旋转与镜像事件。
@immutable
class CameraTransformEvent {
  const CameraTransformEvent({
    required this.rotationDegrees,
    required this.isFrontMirror,
    required this.bufferWidth,
    required this.bufferHeight,
    this.handlesCropAndRotation,
    this.sensorOrientation,
    this.displayRotation,
  });

  final int rotationDegrees;
  final bool isFrontMirror;
  final int bufferWidth;
  final int bufferHeight;
  final bool? handlesCropAndRotation;
  final int? sensorOrientation;
  final int? displayRotation;

  static CameraTransformEvent? fromEvent(Object? raw) {
    if (raw is! Map) return null;
    final type = raw['type']?.toString().trim().toLowerCase();
    if (type != null && type.isNotEmpty && type != 'transform') return null;
    return CameraTransformEvent(
      rotationDegrees: _safeInt(raw['rotationDegrees'], fallback: 0),
      isFrontMirror: raw['isFrontMirror'] == true,
      bufferWidth: _safeInt(raw['bufferWidth'], fallback: 0, min: 0),
      bufferHeight: _safeInt(raw['bufferHeight'], fallback: 0, min: 0),
      handlesCropAndRotation: raw['handlesCropAndRotation'] is bool
          ? raw['handlesCropAndRotation'] as bool
          : null,
      sensorOrientation: raw['sensorOrientation'] is num
          ? _safeInt(raw['sensorOrientation'], fallback: 90)
          : null,
      displayRotation: raw['displayRotation'] is num
          ? _safeInt(raw['displayRotation'], fallback: 0)
          : null,
    );
  }
}

/// 相机硬件能力快照（变焦范围、曝光补偿步长与 EV 区间）。
@immutable
class CameraCapabilities {
  const CameraCapabilities({
    this.minZoom = 0.5,
    this.maxZoom = 4.0,
    this.zoomRatio = 1.0,
    this.exposureSupported = true,
    this.minExposureIndex = -12,
    this.maxExposureIndex = 12,
    this.exposureIndex = 0,
    this.exposureStep = 1 / 6,
    this.minEv = -2.0,
    this.maxEv = 2.0,
    this.ev = 0.0,
    this.hasFlash = false,
  });

  static const CameraCapabilities defaults = CameraCapabilities();

  final double minZoom;
  final double maxZoom;
  final double zoomRatio;
  final bool exposureSupported;
  final int minExposureIndex;
  final int maxExposureIndex;
  final int exposureIndex;
  final double exposureStep;
  final double minEv;
  final double maxEv;
  final double ev;
  final bool hasFlash;

  static CameraCapabilities fromRaw(Object? raw) {
    if (raw is! Map) return defaults;
    final minZoom = _safeDouble(raw['minZoom'], fallback: 1.0, min: 0.4);
    final maxZoom = _safeDouble(raw['maxZoom'], fallback: 4.0, min: minZoom);
    final zoomRatio = _safeDouble(
      raw['zoomRatio'],
      fallback: 1.0,
      min: minZoom,
    ).clamp(minZoom, maxZoom);
    final minIndex = _safeInt(raw['minExposureIndex'], fallback: -12);
    final maxIndex = _safeInt(
      raw['maxExposureIndex'],
      fallback: 12,
      min: minIndex,
    );
    final expIndex = _safeInt(raw['exposureIndex'], fallback: 0).clamp(
      minIndex,
      maxIndex,
    );
    final step = _safeDouble(raw['exposureStep'], fallback: 1 / 6, min: 0.01);
    final double rawMinEv = raw['minEv'] is num && (raw['minEv'] as num).isFinite
        ? (raw['minEv'] as num).toDouble()
        : (minIndex * step);
    final double rawMaxEv = raw['maxEv'] is num && (raw['maxEv'] as num).isFinite
        ? (raw['maxEv'] as num).toDouble()
        : (maxIndex * step);
    final double safeMinEv = rawMinEv <= rawMaxEv ? rawMinEv : -2.0;
    final double safeMaxEv = rawMaxEv >= safeMinEv ? rawMaxEv : 2.0;
    final double rawEv = raw['ev'] is num && (raw['ev'] as num).isFinite
        ? (raw['ev'] as num).toDouble()
        : (expIndex * step);
    return CameraCapabilities(
      minZoom: minZoom,
      maxZoom: maxZoom,
      zoomRatio: zoomRatio,
      exposureSupported: raw['exposureSupported'] is bool
          ? raw['exposureSupported'] as bool
          : (maxIndex > minIndex),
      minExposureIndex: minIndex,
      maxExposureIndex: maxIndex,
      exposureIndex: expIndex,
      exposureStep: step,
      minEv: safeMinEv,
      maxEv: safeMaxEv,
      ev: rawEv.clamp(safeMinEv, safeMaxEv),
      hasFlash: raw['hasFlash'] == true,
    );
  }
}

/// 叠影相机拍照落盘结果。
@immutable
class CameraCaptureResult {
  const CameraCaptureResult({
    required this.ok,
    this.record,
    this.errorCode,
  });

  final bool ok;
  final ImportedPhotoRecord? record;
  final String? errorCode;

  factory CameraCaptureResult.fromRaw(Object? raw) {
    if (raw is! Map) {
      return const CameraCaptureResult(ok: false, errorCode: 'capture_failed');
    }
    final ok = raw['ok'] == true;
    final rawRecord = raw['record'];
    ImportedPhotoRecord? record;
    if (ok && rawRecord is Map<Object?, Object?>) {
      final parsed = ImportedPhotoRecord.fromMap(rawRecord);
      if (parsed.path.trim().isNotEmpty) {
        record = parsed;
      }
    }
    final rawErr = raw['errorCode']?.toString().trim();
    final errorCode = rawErr != null && rawErr.isNotEmpty
        ? DiagnosticLogService.sanitizeToken(rawErr, fallback: 'capture_failed')
        : (record == null ? 'capture_failed' : null);
    return CameraCaptureResult(
      ok: ok && record != null,
      record: record,
      errorCode: errorCode,
    );
  }
}

/// 异地双拼 / 中心柔光羽化离线高清合成结果。
@immutable
class RemoteComposeResult {
  const RemoteComposeResult({
    required this.ok,
    this.record,
    this.filePath,
    this.errorCode,
  });

  final bool ok;
  final ImportedPhotoRecord? record;
  final String? filePath;
  final String? errorCode;

  factory RemoteComposeResult.fromRaw(Object? raw) {
    if (raw is! Map) {
      return const RemoteComposeResult(ok: false, errorCode: 'compose_failed');
    }
    final ok = raw['ok'] == true;
    final rawRecord = raw['record'];
    ImportedPhotoRecord? record;
    if (rawRecord is Map<Object?, Object?>) {
      final parsed = ImportedPhotoRecord.fromMap(rawRecord);
      if (parsed.path.trim().isNotEmpty) {
        record = parsed;
      }
    }
    final rawFilePath = raw['filePath']?.toString().trim();
    final filePath = rawFilePath != null && rawFilePath.isNotEmpty
        ? rawFilePath
        : record?.path;
    final rawErr = raw['errorCode']?.toString().trim();
    final hasOutput = record != null || (filePath != null && filePath.isNotEmpty);
    final errorCode = rawErr != null && rawErr.isNotEmpty
        ? DiagnosticLogService.sanitizeToken(rawErr, fallback: 'compose_failed')
        : (ok && hasOutput ? null : 'compose_failed');
    return RemoteComposeResult(
      ok: ok && hasOutput,
      record: record,
      filePath: filePath,
      errorCode: errorCode,
    );
  }
}

/// 「跨时空同框」CameraX 叠影相机与离线同框合成原生桥接服务。
///
/// 通道契约：
/// - `couple_photo_prototype/camera`（MethodChannel）
/// - `couple_photo_prototype/camera_events`（EventChannel）
class OverlayCameraService {
  OverlayCameraService({
    MethodChannel? channel,
    EventChannel? eventsChannel,
  }) : _channel = channel ?? _defaultChannel,
       _eventsChannel = eventsChannel ?? _defaultEventsChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'couple_photo_prototype/camera',
  );
  static const EventChannel _defaultEventsChannel = EventChannel(
    'couple_photo_prototype/camera_events',
  );

  static final OverlayCameraService instance = OverlayCameraService();

  static const String lensBack = 'back';
  static const String lensFront = 'front';
  static const String flashOff = 'off';
  static const String flashAuto = 'auto';
  static const String flashOn = 'on';
  static const String composeModeSplit = 'split';
  static const String composeModeFeatherBlend = 'feather_blend';

  final MethodChannel _channel;
  final EventChannel _eventsChannel;
  int _eventToken = 0;

  /// 检查当前相机权限状态。
  Future<CameraPermissionResult> checkPermission() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('checkPermission');
      return CameraPermissionResult.fromRaw(raw);
    } on MissingPluginException {
      return CameraPermissionResult.denied;
    } on PlatformException {
      return CameraPermissionResult.denied;
    } on TypeError {
      return CameraPermissionResult.denied;
    }
  }

  /// 按需动态申请 `CAMERA` 权限。
  Future<CameraPermissionResult> requestPermission() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('requestPermission');
      return CameraPermissionResult.fromRaw(raw);
    } on MissingPluginException {
      return CameraPermissionResult.denied;
    } on PlatformException {
      return CameraPermissionResult.denied;
    } on TypeError {
      return CameraPermissionResult.denied;
    }
  }

  /// 打开 CameraX 零拷贝预览纹理。
  Future<CameraPreviewSession?> openCamera({
    String lensFacing = lensBack,
    String aspectRatio = '4_3',
  }) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'openCamera',
        <String, dynamic>{
          'lensFacing': lensFacing == lensFront ? lensFront : lensBack,
          'aspectRatio': aspectRatio == '16_9' ? '16_9' : '4_3',
        },
      );
      return CameraPreviewSession.fromRaw(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      DiagnosticLogService.instance.record(
        module: 'overlay_camera',
        action: 'open',
        code: DiagnosticLogService.sanitizeToken(
          error.code,
          fallback: 'camera_unavailable',
        ),
      );
      return null;
    } on TypeError {
      return null;
    }
  }

  /// 切换前后摄像头并返回最新纹理旋转与镜像元数据。
  Future<CameraPreviewSession?> switchLens({
    required String lensFacing,
  }) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'switchLens',
        <String, dynamic>{
          'lensFacing': lensFacing == lensFront ? lensFront : lensBack,
        },
      );
      return CameraPreviewSession.fromRaw(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// 设置闪光灯模式（`'off'` | `'auto'` | `'on'`）。
  Future<bool> setFlashMode({required String mode}) async {
    final normalized = switch (mode) {
      flashAuto => flashAuto,
      flashOn => flashOn,
      _ => flashOff,
    };
    return _invokeOkBool('setFlashMode', <String, dynamic>{'mode': normalized});
  }

  /// 设置线性变焦倍率（旧接口保持向下兼容）。
  Future<bool> setZoom({required double ratio}) async {
    if (!ratio.isFinite || ratio <= 0) return false;
    return _invokeOkBool('setZoom', <String, dynamic>{'ratio': ratio});
  }

  /// V10.0 设置平滑变焦倍率，返回硬件钳制后的实际倍率。
  Future<({bool ok, double zoomRatio, double minZoom, double maxZoom})>
  setZoomRatio({required double ratio}) async {
    if (!ratio.isFinite || ratio <= 0) {
      return (ok: false, zoomRatio: 1.0, minZoom: 1.0, maxZoom: 4.0);
    }
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'setZoomRatio',
        <String, dynamic>{'ratio': ratio},
      );
      if (raw is Map) {
        final ok = raw['ok'] == true;
        final minZ = _safeDouble(raw['minZoom'], fallback: 0.5, min: 0.4);
        final maxZ = _safeDouble(raw['maxZoom'], fallback: 4.0, min: minZ);
        final applied = _safeDouble(
          raw['zoomRatio'],
          fallback: ratio,
          min: minZ,
        ).clamp(minZ, maxZ);
        return (ok: ok, zoomRatio: applied, minZoom: minZ, maxZoom: maxZ);
      }
      if (raw is bool) {
        return (ok: raw, zoomRatio: ratio, minZoom: 0.5, maxZoom: 4.0);
      }
      return (ok: false, zoomRatio: ratio, minZoom: 0.5, maxZoom: 4.0);
    } on MissingPluginException {
      final ok = await setZoom(ratio: ratio);
      return (ok: ok, zoomRatio: ratio, minZoom: 0.5, maxZoom: 4.0);
    } on PlatformException {
      return (ok: false, zoomRatio: ratio, minZoom: 0.5, maxZoom: 4.0);
    } on TypeError {
      return (ok: false, zoomRatio: ratio, minZoom: 0.5, maxZoom: 4.0);
    }
  }

  /// V10.0 设置相机曝光补偿（支持传入 EV 浮点值或离散硬件 index）。
  Future<({bool ok, double ev, int index})> setExposureCompensation({
    double? ev,
    int? index,
  }) async {
    final Map<String, dynamic> args = <String, dynamic>{};
    if (ev != null && ev.isFinite) {
      args['ev'] = ev;
    } else if (index != null) {
      args['index'] = index;
    } else {
      return (ok: false, ev: 0.0, index: 0);
    }
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'setExposureCompensation',
        args,
      );
      if (raw is Map) {
        final ok = raw['ok'] == true;
        final appliedEv = raw['ev'] is num && (raw['ev'] as num).isFinite
            ? (raw['ev'] as num).toDouble()
            : (ev ?? 0.0);
        final appliedIdx = _safeInt(raw['index'], fallback: index ?? 0);
        return (ok: ok, ev: appliedEv, index: appliedIdx);
      }
      if (raw is bool) {
        return (ok: raw, ev: ev ?? 0.0, index: index ?? 0);
      }
      return (ok: false, ev: ev ?? 0.0, index: index ?? 0);
    } on MissingPluginException {
      return (ok: false, ev: ev ?? 0.0, index: index ?? 0);
    } on PlatformException {
      return (ok: false, ev: ev ?? 0.0, index: index ?? 0);
    } on TypeError {
      return (ok: false, ev: ev ?? 0.0, index: index ?? 0);
    }
  }

  /// V10.0 查询当前相机的变焦与曝光硬件能力。
  Future<CameraCapabilities> getCameraCapabilities() async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'getCameraCapabilities',
      );
      return CameraCapabilities.fromRaw(raw);
    } on MissingPluginException {
      return CameraCapabilities.defaults;
    } on PlatformException {
      return CameraCapabilities.defaults;
    } on TypeError {
      return CameraCapabilities.defaults;
    }
  }

  /// 点按对焦与测光（归一化坐标 `0.0–1.0`）。
  Future<bool> focusAt({required double x, required double y}) async {
    if (!x.isFinite || !y.isFinite) return false;
    return _invokeOkBool('focusAt', <String, dynamic>{
      'x': x.clamp(0.0, 1.0),
      'y': y.clamp(0.0, 1.0),
    });
  }

  /// 使用原生 640px 灰度 Sobel 算法生成透明白轮廓线稿 PNG（落盘 `cacheDir/camera_cache/`）。
  Future<String?> buildEdgeOutline({
    required String sourcePath,
    int maxEdge = 640,
  }) async {
    final cleanPath = sourcePath.trim();
    if (cleanPath.isEmpty) return null;
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'buildEdgeOutline',
        <String, dynamic>{
          'sourcePath': cleanPath,
          'maxEdge': maxEdge.clamp(256, 1280),
        },
      );
      if (raw is Map) {
        final outlinePath = raw['outlinePath']?.toString().trim();
        return outlinePath != null && outlinePath.isNotEmpty
            ? outlinePath
            : null;
      }
      if (raw is String && raw.trim().isNotEmpty) {
        return raw.trim();
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// 拍摄原片并落盘至 `user_photos/`（含完整 EXIF 与单趟 SHA-256/dHash）。
  Future<CameraCaptureResult> capturePhoto({
    bool mirrorHorizontal = false,
    bool spaceSaver = false,
  }) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'capturePhoto',
        <String, dynamic>{
          'mirrorHorizontal': mirrorHorizontal,
          'spaceSaver': spaceSaver,
        },
      );
      return CameraCaptureResult.fromRaw(raw);
    } on MissingPluginException {
      return const CameraCaptureResult(ok: false, errorCode: 'unsupported');
    } on PlatformException catch (error) {
      return CameraCaptureResult(
        ok: false,
        errorCode: DiagnosticLogService.sanitizeToken(
          error.code,
          fallback: 'capture_failed',
        ),
      );
    } on TypeError {
      return const CameraCaptureResult(ok: false, errorCode: 'capture_failed');
    }
  }

  /// 离线高清合成异地双拼（`split`）或中心柔光羽化同框（`feather_blend`）。
  Future<RemoteComposeResult> composeRemotePair({
    required String leftPath,
    required String rightPath,
    String mode = composeModeSplit,
    double featherWidthRatio = 0.16,
    String? leftLabel,
    String? rightLabel,
    bool saveToLibrary = true,
  }) async {
    final cleanLeft = leftPath.trim();
    final cleanRight = rightPath.trim();
    if (cleanLeft.isEmpty || cleanRight.isEmpty) {
      return const RemoteComposeResult(
        ok: false,
        errorCode: 'invalid_argument',
      );
    }
    final normalizedMode = mode == composeModeFeatherBlend
        ? composeModeFeatherBlend
        : composeModeSplit;
    final cleanFeather = featherWidthRatio.isFinite
        ? featherWidthRatio.clamp(0.05, 0.40)
        : 0.16;
    final args = <String, dynamic>{
      'leftPath': cleanLeft,
      'rightPath': cleanRight,
      'mode': normalizedMode,
      'featherWidthRatio': cleanFeather,
      if (leftLabel != null && leftLabel.trim().isNotEmpty)
        'leftLabel': leftLabel.trim(),
      if (rightLabel != null && rightLabel.trim().isNotEmpty)
        'rightLabel': rightLabel.trim(),
      'saveToLibrary': saveToLibrary,
    };
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'composeRemotePair',
        args,
      );
      return RemoteComposeResult.fromRaw(raw);
    } on MissingPluginException {
      return const RemoteComposeResult(ok: false, errorCode: 'unsupported');
    } on PlatformException catch (error) {
      return RemoteComposeResult(
        ok: false,
        errorCode: DiagnosticLogService.sanitizeToken(
          error.code,
          fallback: 'compose_failed',
        ),
      );
    } on TypeError {
      return const RemoteComposeResult(ok: false, errorCode: 'compose_failed');
    }
  }

  /// 关闭相机并释放纹理及 `camera_cache/` 临时轮廓文件。
  Future<bool> closeCamera() => _invokeOkBool('closeCamera', null);

  /// 监听硬件旋转角与前摄镜像变更流。
  Stream<CameraTransformEvent> watchTransformEvents() => _eventsChannel
      .receiveBroadcastStream(++_eventToken)
      .map(CameraTransformEvent.fromEvent)
      .where((event) => event != null)
      .cast<CameraTransformEvent>()
      .handleError(
        (Object _) {},
        test: (error) =>
            error is PlatformException ||
            error is MissingPluginException ||
            error is TypeError,
      );

  Future<bool> _invokeOkBool(
    String method,
    Map<String, dynamic>? arguments,
  ) async {
    try {
      final raw = arguments == null
          ? await _channel.invokeMethod<Object?>(method)
          : await _channel.invokeMethod<Object?>(method, arguments);
      if (raw is bool) return raw;
      if (raw is Map) return raw['ok'] == true;
      return false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TypeError {
      return false;
    }
  }
}

int _safeInt(Object? raw, {required int fallback, int? min}) {
  if (raw is! num || !raw.isFinite) return fallback;
  final value = raw.toInt();
  if (min != null && value < min) return min;
  return value;
}

double _safeDouble(Object? raw, {required double fallback, double? min}) {
  if (raw is! num || !raw.isFinite) return fallback;
  final value = raw.toDouble();
  if (min != null && value < min) return min;
  return value;
}
