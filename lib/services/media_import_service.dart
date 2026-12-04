import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'diagnostic_log_service.dart';

/// 从系统相册导入或系统相机拍摄并持久化到应用私有目录的照片元数据。
class ImportedPhotoRecord {
  const ImportedPhotoRecord({
    required this.path,
    required this.width,
    required this.height,
    required this.aspectHint,
    required this.dateLabel,
    required this.timeLabel,
    required this.createdAtMs,
    this.takenAtMs,
    this.takenTimeSource,
    this.exifSummary,
    this.mediaType,
    this.motionVideoPath,
    this.motionDurationMs,
    this.hasMotionAudio,
    this.operationId,
    this.itemIndex,
  });

  final String path;
  final int width;
  final int height;
  final String aspectHint;
  final String dateLabel;
  final String timeLabel;
  final int createdAtMs;
  final int? takenAtMs;
  final String? takenTimeSource;
  final String? exifSummary;
  final String? mediaType;
  final String? motionVideoPath;
  final int? motionDurationMs;
  final bool? hasMotionAudio;
  final String? operationId;
  final int? itemIndex;

  String? get stablePhotoId => operationId == null || itemIndex == null
      ? null
      : 'import:$operationId:$itemIndex';

  factory ImportedPhotoRecord.fromMap(
    Map<Object?, Object?> map, {
    String? operationId,
    int? itemIndex,
  }) {
    final rawMediaType = map['mediaType'];
    final rawMotionVideoPath = map['motionVideoPath'];
    final rawMotionDurationMs = map['motionDurationMs'];
    final rawHasMotionAudio = map['hasMotionAudio'];
    return ImportedPhotoRecord(
      path: (map['path'] as String?) ?? '',
      width: (map['width'] as num?)?.toInt() ?? 1080,
      height: (map['height'] as num?)?.toInt() ?? 1440,
      aspectHint: (map['aspectHint'] as String?) ?? 'portrait',
      dateLabel: (map['dateLabel'] as String?) ?? '2026.12.02',
      timeLabel: (map['timeLabel'] as String?) ?? '12:00',
      createdAtMs:
          (map['createdAtMs'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
      takenAtMs: (map['takenAtMs'] as num?)?.toInt(),
      takenTimeSource: map['takenTimeSource'] as String?,
      exifSummary: map['exifSummary'] as String?,
      mediaType: rawMediaType is String && rawMediaType.trim().isNotEmpty
          ? rawMediaType.trim()
          : null,
      motionVideoPath:
          rawMotionVideoPath is String && rawMotionVideoPath.isNotEmpty
          ? rawMotionVideoPath
          : null,
      motionDurationMs:
          rawMotionDurationMs is num && rawMotionDurationMs > 0
          ? rawMotionDurationMs.toInt()
          : null,
      hasMotionAudio: rawHasMotionAudio is bool ? rawHasMotionAudio : null,
      operationId: operationId,
      itemIndex: itemIndex,
    );
  }
}

/// 媒体导入实时进度事件。
class MediaImportProgress {
  const MediaImportProgress({
    required this.operationId,
    required this.processed,
    required this.total,
    required this.succeeded,
    required this.failed,
  });

  final String operationId;
  final int processed;
  final int total;
  final int succeeded;
  final int failed;

  double get fraction =>
      total <= 0 ? 0.0 : (processed / total).clamp(0.0, 1.0);

  static MediaImportProgress? fromEvent(Object? raw) {
    if (raw is! Map) return null;
    final opId = raw['operationId'];
    final processed = raw['processed'];
    final total = raw['total'];
    final succeeded = raw['succeeded'];
    final failed = raw['failed'];
    if (opId is! String ||
        opId.isEmpty ||
        processed is! num ||
        total is! num ||
        succeeded is! num ||
        failed is! num) {
      return null;
    }
    return MediaImportProgress(
      operationId: opId,
      processed: processed.toInt(),
      total: total.toInt(),
      succeeded: succeeded.toInt(),
      failed: failed.toInt(),
    );
  }
}

enum MediaImportStatus { cancelled, success, partial, failure }

/// 本地音频（相册专属剧场配乐）选择与校验状态。
enum AudioPickStatus { success, cancelled, failure }

/// 本地音频安全导入结果。
@immutable
class AudioPickResult {
  const AudioPickResult({
    required this.status,
    this.path,
    this.title,
    this.durationMs,
    this.errorCode,
  });

  final AudioPickStatus status;
  final String? path;
  final String? title;
  final int? durationMs;
  final String? errorCode;

  static AudioPickResult fromRaw(Object? raw) {
    if (raw is! Map) {
      return const AudioPickResult(
        status: AudioPickStatus.failure,
        errorCode: 'io_error',
      );
    }
    final statusRaw = raw['status'];
    if (statusRaw == 'cancelled') {
      return const AudioPickResult(status: AudioPickStatus.cancelled);
    }
    if (statusRaw == 'success') {
      final path = raw['path'];
      if (path is! String || path.trim().isEmpty) {
        return const AudioPickResult(
          status: AudioPickStatus.failure,
          errorCode: 'decode_failed',
        );
      }
      final rawTitle = raw['title'];
      final rawDuration = raw['durationMs'];
      final title = rawTitle is String && rawTitle.trim().isNotEmpty
          ? rawTitle.trim()
          : '自定义配乐';
      final durationMs = rawDuration is num && rawDuration.isFinite && rawDuration > 0
          ? rawDuration.toInt()
          : null;
      return AudioPickResult(
        status: AudioPickStatus.success,
        path: path,
        title: title,
        durationMs: durationMs,
      );
    }
    final rawCode = raw['errorCode'];
    final code = rawCode is String && rawCode.trim().isNotEmpty
        ? DiagnosticLogService.sanitizeToken(rawCode, fallback: 'io_error')
        : 'io_error';
    return AudioPickResult(
      status: AudioPickStatus.failure,
      errorCode: code,
    );
  }
}

class MediaImportResult {
  const MediaImportResult({
    required this.operationId,
    required this.status,
    required this.photos,
    required this.failureCount,
    this.failureReasons = const <String>[],
  });

  final String? operationId;
  final MediaImportStatus status;
  final List<ImportedPhotoRecord> photos;
  final int failureCount;
  final List<String> failureReasons;
}

/// 媒体导入服务：通过原生通道调用系统照片选择器、系统相机并安全删除私有副本。
class MediaImportService {
  MediaImportService._();

  static final MediaImportService instance = MediaImportService._();

  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/media',
  );
  static const EventChannel _progressChannel = EventChannel(
    'couple_photo_prototype/media_progress',
  );
  int _progressStreamToken = 0;

  /// Watches optional progress without delaying import completion.
  // Keep cancellation attached to the channel, which remains open after import.
  Stream<MediaImportProgress> watchImportProgress() => _progressChannel
      .receiveBroadcastStream(++_progressStreamToken)
      .map(MediaImportProgress.fromEvent)
      .where((progress) => progress != null)
      .cast<MediaImportProgress>()
      .handleError(
        (Object _) {},
        test: (error) =>
            error is PlatformException || error is MissingPluginException,
      );

  static const _failedResult = MediaImportResult(
    operationId: null,
    status: MediaImportStatus.failure,
    photos: <ImportedPhotoRecord>[],
    failureCount: 0,
  );

  Future<MediaImportResult> pickPhotosDetailed({bool spaceSaver = false}) =>
      _importDetailed(
        'pickPhotosDetailed',
        arguments: spaceSaver
            ? const <String, dynamic>{'spaceSaver': true}
            : null,
      );

  Future<MediaImportResult> capturePhotoDetailed() =>
      _importDetailed('capturePhotoDetailed');

  Future<MediaImportResult> _importDetailed(
    String method, {
    Map<String, dynamic>? arguments,
  }) async {
    try {
      final raw = arguments == null
          ? await _channel.invokeMethod<Object?>(method)
          : await _channel.invokeMethod<Object?>(method, arguments);
      return _decodeResult(raw);
    } on PlatformException {
      return _failedResult;
    } on MissingPluginException {
      return _failedResult;
    } on FormatException {
      return _failedResult;
    }
  }

  Future<List<MediaImportResult>> listPendingImports() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('listPendingImports');
      if (raw is! List) throw const FormatException('Invalid pending imports');
      return List<MediaImportResult>.unmodifiable(raw.map(_decodeResult));
    } on PlatformException {
      throw PlatformException(code: 'media_import_unavailable');
    } on MissingPluginException {
      throw PlatformException(code: 'media_import_unavailable');
    }
  }

  Future<bool> acknowledgeImport(String operationId) async {
    try {
      return await _channel.invokeMethod<bool>('acknowledgeImport', {
            'operationId': operationId,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    } on TypeError {
      return false;
    }
  }

  static MediaImportResult _decodeResult(Object? raw) {
    if (raw is! Map) throw const FormatException('Invalid import result');
    final id = raw['operationId'];
    final statusValue = raw['status'];
    final items = raw['items'];
    if ((id != null && (id is! String || id.isEmpty)) ||
        statusValue is! String ||
        items is! List) {
      throw const FormatException('Invalid import result');
    }
    final statuses = MediaImportStatus.values.where(
      (s) => s.name == statusValue,
    );
    if (statuses.isEmpty) throw const FormatException('Invalid import status');
    final status = statuses.single;
    final photos = <ImportedPhotoRecord>[];
    final failureReasons = <String>[];
    final indices = <int>{};
    var failures = 0;
    for (final item in items) {
      if (item is! Map || item['index'] is! int) {
        throw const FormatException('Invalid import item');
      }
      final index = item['index'] as int;
      if (index < 0 || !indices.add(index)) {
        throw const FormatException('Invalid import item');
      }
      final record = item['record'];
      final error = item['errorCode'];
      if (record is Map && error == null) {
        if (record['path'] is! String ||
            (record['path'] as String).isEmpty ||
            record['width'] is! int ||
            (record['width'] as int) <= 0 ||
            record['height'] is! int ||
            (record['height'] as int) <= 0) {
          throw const FormatException('Invalid imported photo');
        }
        try {
          photos.add(
            ImportedPhotoRecord.fromMap(
              record,
              operationId: id as String?,
              itemIndex: index,
            ),
          );
        } on TypeError {
          throw const FormatException('Invalid imported photo');
        }
      } else if (record == null && error is String && error.isNotEmpty) {
        failures++;
        failureReasons.add(error);
      } else {
        throw const FormatException('Invalid import item');
      }
    }
    if ((status == MediaImportStatus.cancelled && items.isNotEmpty) ||
        (status == MediaImportStatus.success &&
            (photos.isEmpty || failures != 0)) ||
        (status == MediaImportStatus.partial &&
            (photos.isEmpty || failures == 0)) ||
        (status == MediaImportStatus.failure && photos.isNotEmpty)) {
      throw const FormatException('Inconsistent import result');
    }
    return MediaImportResult(
      operationId: id as String?,
      status: status,
      photos: List<ImportedPhotoRecord>.unmodifiable(photos),
      failureCount: failures,
      failureReasons: List<String>.unmodifiable(failureReasons),
    );
  }

  /// 调起系统相册多选，返回拷贝后的私有目录照片列表。
  Future<List<ImportedPhotoRecord>> pickPhotos({bool spaceSaver = false}) async {
    try {
      final raw = spaceSaver
          ? await _channel.invokeMethod<List<Object?>>(
              'pickPhotos',
              const <String, dynamic>{'spaceSaver': true},
            )
          : await _channel.invokeMethod<List<Object?>>('pickPhotos');
      if (raw == null) return const <ImportedPhotoRecord>[];
      return raw
          .whereType<Map<Object?, Object?>>()
          .map(ImportedPhotoRecord.fromMap)
          .where((record) => record.path.isNotEmpty)
          .toList(growable: false);
    } on MissingPluginException {
      return const <ImportedPhotoRecord>[];
    } on PlatformException {
      return const <ImportedPhotoRecord>[];
    }
  }

  /// 调起系统相机拍照，成功返回私有目录照片记录，取消返回 null。
  Future<ImportedPhotoRecord?> capturePhoto() async {
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
        'capturePhoto',
      );
      if (raw == null) return null;
      final record = ImportedPhotoRecord.fromMap(raw);
      return record.path.isEmpty ? null : record;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// 调起系统 SAF 选择本地音频并校验解码后落盘至私有 `user_audio/` 目录。
  Future<AudioPickResult> pickAudio() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('pickAudio');
      final result = AudioPickResult.fromRaw(raw);
      if (result.status == AudioPickStatus.failure) {
        DiagnosticLogService.instance.record(
          module: 'media',
          action: 'pick_audio',
          code: result.errorCode ?? 'io_error',
        );
      }
      return result;
    } on MissingPluginException {
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'pick_audio',
        code: 'unsupported',
      );
      return const AudioPickResult(
        status: AudioPickStatus.failure,
        errorCode: 'unsupported',
      );
    } on PlatformException catch (error) {
      final code = DiagnosticLogService.sanitizeToken(
        error.code,
        fallback: 'io_error',
      );
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'pick_audio',
        code: code,
      );
      return AudioPickResult(
        status: AudioPickStatus.failure,
        errorCode: code,
      );
    } on TypeError {
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'pick_audio',
        code: 'io_error',
      );
      return const AudioPickResult(
        status: AudioPickStatus.failure,
        errorCode: 'io_error',
      );
    }
  }

  /// 读取原生侧最近脱敏诊断日志环快照。
  Future<List<Map<String, Object?>>> fetchNativeDiagnostics() async {
    try {
      final raw = await _channel.invokeMethod<List<Object?>>(
        'exportDiagnostics',
      );
      if (raw == null) return const <Map<String, Object?>>[];
      return raw
          .whereType<Map<Object?, Object?>>()
          .map(
            (entry) => entry.map(
              (key, value) => MapEntry(key.toString(), value),
            ),
          )
          .toList(growable: false);
    } on MissingPluginException {
      return const <Map<String, Object?>>[];
    } on PlatformException {
      return const <Map<String, Object?>>[];
    } on TypeError {
      return const <Map<String, Object?>>[];
    }
  }

  /// 安全删除应用私有媒体文件（原生白名单校验 `user_photos/` 与 `user_audio/` 目录）。
  Future<bool> deleteLocalFile(String path) async {
    if (path.startsWith('assets/') || path.isEmpty) return false;
    try {
      final deleted = await _channel.invokeMethod<bool>(
        'deletePhotoFile',
        <String, dynamic>{'path': path},
      );
      return deleted ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 将生成的明信片 PNG 写入系统相册（Pictures/WithYou），返回保存位置或结构化错误码。
  Future<({String? label, String? errorCode})> savePostcardToGalleryDetailed(
    Uint8List pngBytes, {
    required String fileName,
  }) async {
    if (pngBytes.isEmpty) {
      return (label: null, errorCode: 'invalid_image');
    }
    try {
      final res = await _channel.invokeMethod<Map<Object?, Object?>>(
        'saveImageToGallery',
        <String, dynamic>{
          'bytes': pngBytes,
          'fileName': fileName,
        },
      );
      if (res != null && res['ok'] == true) {
        return (
          label: (res['label'] as String?) ?? '系统相册 Pictures/WithYou',
          errorCode: null,
        );
      }
      final rawCode = res?['errorCode'] as String?;
      return (
        label: null,
        errorCode: (rawCode != null && rawCode.trim().isNotEmpty)
            ? rawCode.trim()
            : 'save_failed',
      );
    } on MissingPluginException {
      return (label: null, errorCode: 'unsupported');
    } on PlatformException catch (e) {
      return (
        label: null,
        errorCode: e.code.trim().isNotEmpty ? e.code.trim() : 'save_failed',
      );
    }
  }

  /// 将生成的明信片 PNG 写入系统相册（Pictures/WithYou），返回保存位置描述，失败返回 null。
  Future<String?> savePostcardToGallery(
    Uint8List pngBytes, {
    required String fileName,
  }) async {
    final result = await savePostcardToGalleryDetailed(
      pngBytes,
      fileName: fileName,
    );
    return result.label;
  }

  /// 调起系统原生分享面板分享生成的明信片 PNG。
  Future<bool> sharePostcard(
    Uint8List pngBytes, {
    required String fileName,
    String? text,
  }) async {
    if (pngBytes.isEmpty) return false;
    try {
      final shared = await _channel.invokeMethod<bool>(
        'shareImage',
        <String, dynamic>{
          'bytes': pngBytes,
          'fileName': fileName,
          if (text != null && text.isNotEmpty) 'text': text,
        },
      );
      return shared ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
