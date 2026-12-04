import 'package:flutter/services.dart';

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

  /// Watches optional progress without delaying import completion.
  // Keep cancellation attached to the channel, which remains open after import.
  Stream<MediaImportProgress> watchImportProgress() => _progressChannel
      .receiveBroadcastStream()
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

  Future<MediaImportResult> pickPhotosDetailed() =>
      _importDetailed('pickPhotosDetailed');

  Future<MediaImportResult> capturePhotoDetailed() =>
      _importDetailed('capturePhotoDetailed');

  Future<MediaImportResult> _importDetailed(String method) async {
    try {
      return _decodeResult(await _channel.invokeMethod<Object?>(method));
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
  Future<List<ImportedPhotoRecord>> pickPhotos() async {
    try {
      final raw = await _channel.invokeMethod<List<Object?>>('pickPhotos');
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

  /// 安全删除应用私有照片文件（仅限 user_photos 目录）。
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

  /// 将生成的明信片 PNG 写入系统相册（Pictures/WithYou），返回保存位置描述，失败返回 null。
  Future<String?> savePostcardToGallery(
    Uint8List pngBytes, {
    required String fileName,
  }) async {
    if (pngBytes.isEmpty) return null;
    try {
      final res = await _channel.invokeMethod<Map<Object?, Object?>>(
        'saveImageToGallery',
        <String, dynamic>{
          'bytes': pngBytes,
          'fileName': fileName,
        },
      );
      if (res != null && res['ok'] == true) {
        return (res['label'] as String?) ?? '系统相册 Pictures/WithYou';
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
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
