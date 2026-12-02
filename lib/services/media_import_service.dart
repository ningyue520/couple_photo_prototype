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
  });

  final String path;
  final int width;
  final int height;
  final String aspectHint;
  final String dateLabel;
  final String timeLabel;
  final int createdAtMs;

  factory ImportedPhotoRecord.fromMap(Map<Object?, Object?> map) {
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
    );
  }
}

/// 媒体导入服务：通过原生通道调用系统照片选择器、系统相机并安全删除私有副本。
class MediaImportService {
  MediaImportService._();

  static final MediaImportService instance = MediaImportService._();

  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/media',
  );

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
}
