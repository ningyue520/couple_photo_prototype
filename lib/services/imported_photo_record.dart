part of 'media_import_service.dart';

/// 兼容 V7 命名别名，指向统一的媒体导入记录模型。
typedef ImportedMediaAsset = ImportedPhotoRecord;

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
    this.sha256,
    this.dHash,
    this.fileSizeBytes,
    this.motionWidth,
    this.motionHeight,
    this.motionRotation,
    this.latitude,
    this.longitude,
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
  final String? sha256;
  final String? dHash;
  final int? fileSizeBytes;
  final int? motionWidth;
  final int? motionHeight;
  final int? motionRotation;
  final double? latitude;
  final double? longitude;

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
    final rawSha256 = map['sha256'];
    final rawDHash = map['dHash'];
    final rawFileSizeBytes = map['fileSizeBytes'];
    final rawMotionWidth = map['motionWidth'];
    final rawMotionHeight = map['motionHeight'];
    final rawMotionRotation = map['motionRotation'];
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
      sha256: rawSha256 is String && rawSha256.trim().isNotEmpty
          ? rawSha256.trim()
          : null,
      dHash: rawDHash is String && rawDHash.trim().isNotEmpty
          ? rawDHash.trim()
          : null,
      fileSizeBytes:
          rawFileSizeBytes is num &&
              rawFileSizeBytes.isFinite &&
              rawFileSizeBytes >= 0
          ? rawFileSizeBytes.toInt()
          : null,
      motionWidth:
          rawMotionWidth is num && rawMotionWidth.isFinite && rawMotionWidth > 0
          ? rawMotionWidth.toInt()
          : null,
      motionHeight:
          rawMotionHeight is num &&
              rawMotionHeight.isFinite &&
              rawMotionHeight > 0
          ? rawMotionHeight.toInt()
          : null,
      motionRotation: rawMotionRotation is num && rawMotionRotation.isFinite
          ? rawMotionRotation.toInt()
          : null,
      latitude: _optionalCoord(map['latitude'], maxAbs: 90.0),
      longitude: _optionalCoord(map['longitude'], maxAbs: 180.0),
    );
  }
}
