import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 本机相册读取权限状态（兼容 Android 14+ 部分授权 `limited`）。
enum LocalGalleryPermissionStatus {
  granted,
  limited,
  denied,
  permanentlyDenied;

  bool get canReadMedia =>
      this == LocalGalleryPermissionStatus.granted ||
      this == LocalGalleryPermissionStatus.limited;

  static LocalGalleryPermissionStatus fromRaw(Object? raw) {
    final String? status;
    if (raw is Map) {
      status = raw['status']?.toString();
    } else if (raw is String) {
      status = raw;
    } else {
      status = null;
    }
    return switch (status?.trim().toLowerCase()) {
      'granted' => LocalGalleryPermissionStatus.granted,
      'limited' => LocalGalleryPermissionStatus.limited,
      'permanently_denied' => LocalGalleryPermissionStatus.permanentlyDenied,
      _ => LocalGalleryPermissionStatus.denied,
    };
  }
}

/// 手机相册分类目录模型（对应 MediaStore `BUCKET_ID` 聚合）。
@immutable
class LocalMediaBucket {
  const LocalMediaBucket({
    required this.id,
    required this.name,
    required this.count,
    this.coverId,
    this.coverUri,
  });

  static const String allBucketId = '__all__';

  final String id;
  final String name;
  final int count;
  final String? coverId;
  final String? coverUri;

  bool get isAllBucket => id == allBucketId;

  static LocalMediaBucket? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString().trim() ?? '';
    final name = raw['name']?.toString().trim() ?? '';
    if (id.isEmpty || name.isEmpty) return null;
    final rawCount = raw['count'];
    final count = rawCount is num && rawCount.isFinite && rawCount >= 0
        ? rawCount.toInt()
        : 0;
    final rawCoverId = raw['coverId']?.toString().trim();
    final rawCoverUri = raw['coverUri']?.toString().trim();
    return LocalMediaBucket(
      id: id,
      name: name,
      count: count,
      coverId: rawCoverId != null && rawCoverId.isNotEmpty ? rawCoverId : null,
      coverUri: rawCoverUri != null && rawCoverUri.isNotEmpty
          ? rawCoverUri
          : null,
    );
  }
}

/// 手机本地单张媒体条目元数据（含快速媒体类型及后续异步探测结果）。
@immutable
class LocalMediaAsset {
  const LocalMediaAsset({
    required this.id,
    required this.uri,
    required this.displayName,
    required this.mimeType,
    required this.width,
    required this.height,
    required this.dateModifiedSec,
    this.dateTakenMs,
    this.sizeBytes = 0,
    this.bucketName,
    this.isScreenshot = false,
    this.quickMediaKind = kindStill,
  });

  static const String kindStill = 'still';
  static const String kindMotionPhoto = 'motion_photo';
  static const String kindAnimatedGif = 'animated_gif';
  static const String kindAnimatedWebp = 'animated_webp';
  static const String kindAnimatedPng = 'animated_png';

  final String id;
  final String uri;
  final String displayName;
  final String mimeType;
  final int width;
  final int height;
  final int dateModifiedSec;
  final int? dateTakenMs;
  final int sizeBytes;
  final String? bucketName;
  final bool isScreenshot;
  final String quickMediaKind;

  bool get isLivePhoto => quickMediaKind == kindMotionPhoto;
  bool get isAnimatedGif => quickMediaKind == kindAnimatedGif;
  bool get isAnimatedWebp => quickMediaKind == kindAnimatedWebp;
  bool get isAnimatedPng => quickMediaKind == kindAnimatedPng;
  bool get isAnimatedOrLive => quickMediaKind != kindStill;

  /// 选图器缩略图右下角展示徽章：`LIVE` / `GIF` / `WEBP` / `APNG` 或 `null`。
  String? get badgeLabel => badgeLabelForKind(quickMediaKind);

  static String? badgeLabelForKind(String? kind) {
    return switch (kind?.trim().toLowerCase()) {
      kindMotionPhoto => 'LIVE',
      kindAnimatedGif => 'GIF',
      kindAnimatedWebp => 'WEBP',
      kindAnimatedPng => 'APNG',
      _ => null,
    };
  }

  static String normalizeMediaKind(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      kindMotionPhoto => kindMotionPhoto,
      kindAnimatedGif => kindAnimatedGif,
      kindAnimatedWebp => kindAnimatedWebp,
      kindAnimatedPng => kindAnimatedPng,
      _ => kindStill,
    };
  }

  LocalMediaAsset copyWith({String? quickMediaKind}) {
    return LocalMediaAsset(
      id: id,
      uri: uri,
      displayName: displayName,
      mimeType: mimeType,
      width: width,
      height: height,
      dateModifiedSec: dateModifiedSec,
      dateTakenMs: dateTakenMs,
      sizeBytes: sizeBytes,
      bucketName: bucketName,
      isScreenshot: isScreenshot,
      quickMediaKind: quickMediaKind == null
          ? this.quickMediaKind
          : normalizeMediaKind(quickMediaKind),
    );
  }

  static LocalMediaAsset? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString().trim() ?? '';
    final uri = raw['uri']?.toString().trim() ?? '';
    if (id.isEmpty || uri.isEmpty) return null;
    final displayName = raw['displayName']?.toString().trim() ?? '';
    final mimeType = raw['mimeType']?.toString().trim() ?? 'image/jpeg';
    final width = _safeInt(raw['width'], fallback: 0, min: 0);
    final height = _safeInt(raw['height'], fallback: 0, min: 0);
    final dateModifiedSec = _safeInt(raw['dateModifiedSec'], fallback: 0, min: 0);
    final rawDateTaken = raw['dateTakenMs'];
    final dateTakenMs = rawDateTaken is num && rawDateTaken.isFinite
        ? rawDateTaken.toInt()
        : null;
    final sizeBytes = _safeInt(raw['sizeBytes'], fallback: 0, min: 0);
    final rawBucketName = raw['bucketName']?.toString().trim();
    final isScreenshot = raw['isScreenshot'] == true;
    final quickMediaKind = normalizeMediaKind(
      raw['quickMediaKind']?.toString(),
    );
    return LocalMediaAsset(
      id: id,
      uri: uri,
      displayName: displayName,
      mimeType: mimeType,
      width: width,
      height: height,
      dateModifiedSec: dateModifiedSec,
      dateTakenMs: dateTakenMs,
      sizeBytes: sizeBytes,
      bucketName: rawBucketName != null && rawBucketName.isNotEmpty
          ? rawBucketName
          : null,
      isScreenshot: isScreenshot,
      quickMediaKind: quickMediaKind,
    );
  }
}

/// 本地媒体分页返回结果。
@immutable
class LocalMediaPage {
  const LocalMediaPage({
    required this.items,
    required this.hasMore,
  });

  static const LocalMediaPage empty = LocalMediaPage(
    items: <LocalMediaAsset>[],
    hasMore: false,
  );

  final List<LocalMediaAsset> items;
  final bool hasMore;
}

/// 本地媒体按时间区间扫描结果（供「扫描今日拍摄」使用）。
@immutable
class LocalMediaRangeResult {
  const LocalMediaRangeResult({
    required this.items,
    required this.totalCount,
  });

  static const LocalMediaRangeResult empty = LocalMediaRangeResult(
    items: <LocalMediaAsset>[],
    totalCount: 0,
  );

  final List<LocalMediaAsset> items;
  final int totalCount;
}

/// 本机全分类相册原生桥接服务（通道 `couple_photo_prototype/local_gallery`）。
class LocalMediaGalleryService {
  LocalMediaGalleryService({MethodChannel? channel})
    : _channel = channel ?? _defaultChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'couple_photo_prototype/local_gallery',
  );

  static final LocalMediaGalleryService instance = LocalMediaGalleryService();

  static const int _maxThumbCacheEntries = 240;

  final MethodChannel _channel;
  final LinkedHashMap<String, Uint8List> _thumbCache =
      LinkedHashMap<String, Uint8List>();

  /// 清空内存缩略图缓存（例如退出选图器或低内存回调时释放）。
  void clearThumbnailCache() {
    _thumbCache.clear();
  }

  /// 检查当前相册读取权限状态。
  Future<LocalGalleryPermissionStatus> checkPermission() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('checkPermission');
      return LocalGalleryPermissionStatus.fromRaw(raw);
    } on MissingPluginException {
      return LocalGalleryPermissionStatus.denied;
    } on PlatformException {
      return LocalGalleryPermissionStatus.denied;
    } on TypeError {
      return LocalGalleryPermissionStatus.denied;
    }
  }

  /// 动态申请相册读取权限（兼容 Android 14+ 部分授权）。
  Future<LocalGalleryPermissionStatus> requestPermission() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('requestPermission');
      return LocalGalleryPermissionStatus.fromRaw(raw);
    } on MissingPluginException {
      return LocalGalleryPermissionStatus.denied;
    } on PlatformException {
      return LocalGalleryPermissionStatus.denied;
    } on TypeError {
      return LocalGalleryPermissionStatus.denied;
    }
  }

  /// 引导永久拒权用户前往系统应用权限设置页。
  Future<bool> openAppSettings() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('openAppSettings');
      return raw == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TypeError {
      return false;
    }
  }

  /// 聚合手机全部相册目录（首项为 `id='__all__'`, `name='全部照片'`）。
  Future<List<LocalMediaBucket>> listBuckets() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('listBuckets');
      final List<Object?>? rawList;
      if (raw is Map && raw['buckets'] is List) {
        rawList = raw['buckets'] as List<Object?>;
      } else if (raw is List<Object?>) {
        rawList = raw;
      } else {
        rawList = null;
      }
      if (rawList == null) return const <LocalMediaBucket>[];
      return List<LocalMediaBucket>.unmodifiable(
        rawList.map(LocalMediaBucket.fromMap).whereType<LocalMediaBucket>(),
      );
    } on MissingPluginException {
      return const <LocalMediaBucket>[];
    } on PlatformException {
      return const <LocalMediaBucket>[];
    } on TypeError {
      return const <LocalMediaBucket>[];
    }
  }

  /// 按分类目录分页加载媒体条目。
  Future<LocalMediaPage> listMedia({
    String bucketId = LocalMediaBucket.allBucketId,
    int offset = 0,
    int limit = 60,
  }) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'listMedia',
        <String, dynamic>{
          'bucketId': bucketId,
          'offset': offset < 0 ? 0 : offset,
          'limit': limit.clamp(1, 200),
        },
      );
      if (raw is! Map) return LocalMediaPage.empty;
      final rawItems = raw['items'];
      final items = rawItems is List
          ? rawItems
                .map(LocalMediaAsset.fromMap)
                .whereType<LocalMediaAsset>()
                .toList(growable: false)
          : const <LocalMediaAsset>[];
      final hasMore = raw['hasMore'] == true;
      return LocalMediaPage(
        items: List<LocalMediaAsset>.unmodifiable(items),
        hasMore: hasMore,
      );
    } on MissingPluginException {
      return LocalMediaPage.empty;
    } on PlatformException {
      return LocalMediaPage.empty;
    } on TypeError {
      return LocalMediaPage.empty;
    }
  }

  /// 按时间区间扫描手机拍摄照片（优先 `DATE_TAKEN`，缺则用 `DATE_ADDED*1000`）。
  Future<LocalMediaRangeResult> listMediaInRange({
    required int startMs,
    required int endMs,
    bool includeScreenshots = false,
    int limit = 200,
  }) async {
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'listMediaInRange',
        <String, dynamic>{
          'startMs': startMs,
          'endMs': endMs,
          'includeScreenshots': includeScreenshots,
          'limit': limit.clamp(1, 500),
        },
      );
      if (raw is! Map) return LocalMediaRangeResult.empty;
      final rawItems = raw['items'];
      final items = rawItems is List
          ? rawItems
                .map(LocalMediaAsset.fromMap)
                .whereType<LocalMediaAsset>()
                .toList(growable: false)
          : const <LocalMediaAsset>[];
      final totalCount = _safeInt(
        raw['totalCount'],
        fallback: items.length,
        min: items.length,
      );
      return LocalMediaRangeResult(
        items: List<LocalMediaAsset>.unmodifiable(items),
        totalCount: totalCount,
      );
    } on MissingPluginException {
      return LocalMediaRangeResult.empty;
    } on PlatformException {
      return LocalMediaRangeResult.empty;
    } on TypeError {
      return LocalMediaRangeResult.empty;
    }
  }

  /// 加载指定 MediaStore ID 的硬件高速缩略图（带 LRU 内存缓存）。
  Future<Uint8List?> loadThumbnail(
    String id, {
    int width = 280,
    int height = 280,
  }) async {
    final cleanId = id.trim();
    if (cleanId.isEmpty) return null;
    final key = '$cleanId:${width}x$height';
    final cached = _thumbCache.remove(key);
    if (cached != null) {
      _thumbCache[key] = cached;
      return cached;
    }
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'loadThumbnail',
        <String, dynamic>{
          'id': cleanId,
          'width': width.clamp(64, 1024),
          'height': height.clamp(64, 1024),
        },
      );
      final Uint8List? bytes;
      if (raw is Uint8List) {
        bytes = raw;
      } else if (raw is List<int>) {
        bytes = Uint8List.fromList(raw);
      } else {
        bytes = null;
      }
      if (bytes == null || bytes.isEmpty) return null;
      _thumbCache[key] = bytes;
      while (_thumbCache.length > _maxThumbCacheEntries) {
        _thumbCache.remove(_thumbCache.keys.first);
      }
      return bytes;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// 后台批量探测实况照片与多帧动图类型（`still` / `animated_gif` / `animated_webp` / `animated_png` / `motion_photo`）。
  Future<Map<String, String>> probeAnimatedBatch(List<String> ids) async {
    final cleanIds = ids
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toList(growable: false);
    if (cleanIds.isEmpty) return const <String, String>{};
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'probeAnimatedBatch',
        <String, dynamic>{'ids': cleanIds},
      );
      final Object? kindsRaw = raw is Map && raw['kinds'] is Map
          ? raw['kinds']
          : raw;
      if (kindsRaw is! Map) return const <String, String>{};
      final result = <String, String>{};
      for (final entry in kindsRaw.entries) {
        final key = entry.key?.toString().trim() ?? '';
        if (key.isEmpty) continue;
        result[key] = LocalMediaAsset.normalizeMediaKind(
          entry.value?.toString(),
        );
      }
      return result;
    } on MissingPluginException {
      return const <String, String>{};
    } on PlatformException {
      return const <String, String>{};
    } on TypeError {
      return const <String, String>{};
    }
  }
}

int _safeInt(Object? raw, {required int fallback, int? min}) {
  if (raw is! num || !raw.isFinite) return fallback;
  final value = raw.toInt();
  if (min != null && value < min) return min;
  return value;
}
