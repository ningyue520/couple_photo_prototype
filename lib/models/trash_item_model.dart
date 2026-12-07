import 'package:flutter/foundation.dart';

import 'album_model.dart';

/// 30 天本地回收站条目类型。
enum TrashItemKind {
  photo('photo'),
  album('album');

  const TrashItemKind(this.storageValue);
  final String storageValue;

  static TrashItemKind fromStorage(String? raw) => switch (raw?.trim()) {
    'album' => TrashItemKind.album,
    _ => TrashItemKind.photo,
  };
}

/// 30 天本地回收站中的单条软删记录（支持单张照片或整本相册及批次撤销）。
@immutable
class TrashItemModel {
  const TrashItemModel({
    required this.id,
    required this.kind,
    required this.deletedAtEpochMs,
    required this.expiresAtEpochMs,
    required this.originalAlbumId,
    required this.originalAlbumTitle,
    this.originalAlbumCategory,
    this.originalBgmPath,
    this.photo,
    this.album,
    this.batchId,
  });

  static const int defaultRetentionDays = 30;
  static const int millisPerDay = 24 * 60 * 60 * 1000;
  static const int defaultRetentionMs = defaultRetentionDays * millisPerDay;

  final String id;
  final TrashItemKind kind;
  final int deletedAtEpochMs;
  final int expiresAtEpochMs;
  final String originalAlbumId;
  final String originalAlbumTitle;
  final String? originalAlbumCategory;
  final String? originalBgmPath;
  final PhotoItem? photo;
  final AlbumModel? album;
  final String? batchId;

  String get trashId => id;
  int get trashedAtMs => deletedAtEpochMs;
  int get expireAtMs => expiresAtEpochMs;

  int remainingDaysAt(DateTime now) {
    final remainingMs = expiresAtEpochMs - now.millisecondsSinceEpoch;
    if (remainingMs <= 0) return 0;
    return (remainingMs + millisPerDay - 1) ~/ millisPerDay;
  }

  int get remainingDays => remainingDaysAt(DateTime.now());

  bool isExpiredAt(DateTime now) =>
      now.millisecondsSinceEpoch >= expiresAtEpochMs;

  bool get isExpired => isExpiredAt(DateTime.now());

  int get totalPhotoCount => switch (kind) {
    TrashItemKind.photo => photo == null ? 0 : 1,
    TrashItemKind.album => album?.photos.length ?? 0,
  };

  List<PhotoItem> get allPhotos => switch (kind) {
    TrashItemKind.photo =>
      photo == null ? const <PhotoItem>[] : <PhotoItem>[photo!],
    TrashItemKind.album => album?.photos ?? const <PhotoItem>[],
  };

  int get estimatedBytes {
    var sum = 0;
    for (final item in allPhotos) {
      final size = item.fileSizeBytes;
      if (size != null && size > 0) {
        sum += size;
      }
    }
    return sum;
  }

  /// 该回收站条目所引用的全部本地私有媒体路径（主图、实况伴生视频与相册专属 BGM）。
  Iterable<String> get referencedLocalMediaPaths sync* {
    final bgmCandidates = <String?>[
      originalBgmPath,
      if (kind == TrashItemKind.album) album?.bgmPath,
    ];
    final seenBgm = <String>{};
    for (final bgm in bgmCandidates) {
      if (bgm != null &&
          bgm.isNotEmpty &&
          !bgm.startsWith('assets/') &&
          !bgm.startsWith('sync://') &&
          seenBgm.add(bgm)) {
        yield bgm;
      }
    }
    for (final item in allPhotos) {
      if (item.isLocalFile && item.assetPath.isNotEmpty) {
        yield item.assetPath;
      }
      if (item.hasLocalMotionVideo) {
        yield item.motionVideoPath!;
      }
    }
  }

  TrashItemModel copyWith({
    String? id,
    TrashItemKind? kind,
    int? deletedAtEpochMs,
    int? expiresAtEpochMs,
    String? originalAlbumId,
    String? originalAlbumTitle,
    String? originalAlbumCategory,
    String? originalBgmPath,
    PhotoItem? photo,
    AlbumModel? album,
    String? batchId,
  }) {
    return TrashItemModel(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      deletedAtEpochMs: deletedAtEpochMs ?? this.deletedAtEpochMs,
      expiresAtEpochMs: expiresAtEpochMs ?? this.expiresAtEpochMs,
      originalAlbumId: originalAlbumId ?? this.originalAlbumId,
      originalAlbumTitle: originalAlbumTitle ?? this.originalAlbumTitle,
      originalAlbumCategory:
          originalAlbumCategory ?? this.originalAlbumCategory,
      originalBgmPath: originalBgmPath ?? this.originalBgmPath,
      photo: photo ?? this.photo,
      album: album ?? this.album,
      batchId: batchId ?? this.batchId,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'kind': kind.storageValue,
    'deletedAtEpochMs': deletedAtEpochMs,
    'expiresAtEpochMs': expiresAtEpochMs,
    'originalAlbumId': originalAlbumId,
    'originalAlbumTitle': originalAlbumTitle,
    'originalAlbumCategory': ?originalAlbumCategory,
    'originalBgmPath': ?originalBgmPath,
    if (photo != null) 'photo': photo!.toJson(),
    if (album != null) 'album': album!.toJson(),
    'batchId': ?batchId,
  };

  factory TrashItemModel.fromJson(Map<String, dynamic> json) {
    final rawPhoto = json['photo'];
    final rawAlbum = json['album'];
    final parsedPhoto = rawPhoto is Map<String, dynamic>
        ? PhotoItem.fromJson(rawPhoto)
        : null;
    final parsedAlbum = rawAlbum is Map<String, dynamic>
        ? AlbumModel.fromJson(rawAlbum)
        : null;
    final rawKind = json['kind'] as String?;
    final kind = rawKind != null
        ? TrashItemKind.fromStorage(rawKind)
        : (parsedAlbum != null ? TrashItemKind.album : TrashItemKind.photo);
    final deletedAt =
        (json['deletedAtEpochMs'] as num?)?.toInt() ??
        (json['trashedAtMs'] as num?)?.toInt() ??
        0;
    final expiresAt =
        (json['expiresAtEpochMs'] as num?)?.toInt() ??
        (json['expireAtMs'] as num?)?.toInt() ??
        (deletedAt + defaultRetentionMs);
    final id = (json['id'] as String?) ?? (json['trashId'] as String?) ?? '';
    final rawCategory = json['originalAlbumCategory'];
    final rawBgm = json['originalBgmPath'];
    return TrashItemModel(
      id: id,
      kind: kind,
      deletedAtEpochMs: deletedAt,
      expiresAtEpochMs: expiresAt,
      originalAlbumId:
          (json['originalAlbumId'] as String?) ?? parsedAlbum?.albumId ?? '',
      originalAlbumTitle:
          (json['originalAlbumTitle'] as String?) ?? parsedAlbum?.title ?? '',
      originalAlbumCategory:
          rawCategory is String && rawCategory.trim().isNotEmpty
          ? rawCategory.trim()
          : parsedAlbum?.category,
      originalBgmPath: rawBgm is String && rawBgm.trim().isNotEmpty
          ? rawBgm.trim()
          : parsedAlbum?.bgmPath,
      photo: parsedPhoto,
      album: parsedAlbum,
      batchId: json['batchId'] is String && (json['batchId'] as String).isNotEmpty
          ? json['batchId'] as String
          : null,
    );
  }
}
