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

/// CameraX 零拷贝纹理会话元数据（含旋转与前摄镜像信息）。
@immutable
class CameraPreviewSession {
  const CameraPreviewSession({
    required this.textureId,
    required this.previewWidth,
    required this.previewHeight,
    required this.rotationDegrees,
    required this.isFrontMirror,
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
  }) {
    return CameraPreviewSession(
      textureId: textureId,
      previewWidth: previewWidth ?? this.previewWidth,
      previewHeight: previewHeight ?? this.previewHeight,
      rotationDegrees: rotationDegrees ?? this.rotationDegrees,
      isFrontMirror: isFrontMirror ?? this.isFrontMirror,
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
      hasFront: raw['hasFront'] is bool ? raw['hasFront'] as bool : true,
      hasBack: raw['hasBack'] is bool ? raw['hasBack'] as bool : true,
      hasFlash: raw['hasFlash'] == true,
      minZoom: minZoom,
      maxZoom: maxZoom,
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
  });

  final int rotationDegrees;
  final bool isFrontMirror;
  final int bufferWidth;
  final int bufferHeight;

  static CameraTransformEvent? fromEvent(Object? raw) {
    if (raw is! Map) return null;
    final type = raw['type']?.toString().trim().toLowerCase();
    if (type != null && type.isNotEmpty && type != 'transform') return null;
    return CameraTransformEvent(
      rotationDegrees: _safeInt(raw['rotationDegrees'], fallback: 0),
      isFrontMirror: raw['isFrontMirror'] == true,
      bufferWidth: _safeInt(raw['bufferWidth'], fallback: 0, min: 0),
      bufferHeight: _safeInt(raw['bufferHeight'], fallback: 0, min: 0),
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

  /// 设置线性变焦倍率。
  Future<bool> setZoom({required double ratio}) async {
    if (!ratio.isFinite || ratio <= 0) return false;
    return _invokeOkBool('setZoom', <String, dynamic>{'ratio': ratio});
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
