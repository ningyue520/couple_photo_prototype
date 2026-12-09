import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

enum PhotoDecodeTier {
  microGrid,
  editorialCard,
  polaroidStage,
  fullHero,
  viewerFit,
  fullZoomable,
}

/// 轻量化首帧静图解码器：对多帧 GIF / 动态 WebP 仅解码首帧并输出单帧流，
/// 避免网格与 3D 叠牌触发无谓的多帧循环动画与内存暴涨。
@immutable
class FirstFrameImageProvider extends ImageProvider<FirstFrameImageProvider> {
  const FirstFrameImageProvider(
    this.assetPath, {
    this.targetWidth,
    this.targetHeight,
    this.scale = 1.0,
    this.preferOriginal = false,
  });

  final String assetPath;
  final int? targetWidth;
  final int? targetHeight;
  final double scale;
  final bool preferOriginal;

  @override
  Future<FirstFrameImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<FirstFrameImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    FirstFrameImageProvider key,
    ImageDecoderCallback decode,
  ) {
    InformationCollector? collector;
    assert(() {
      collector = () => <DiagnosticsNode>[
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<FirstFrameImageProvider>('Image key', key),
      ];
      return true;
    }());
    return _GuardedOneFrameImageStreamCompleter(
      _loadFirstFrame(key),
      informationCollector: collector,
    );
  }

  Future<ImageInfo> _loadFirstFrame(FirstFrameImageProvider key) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      final blobKey = PhotoImageProviders.extractSyncBlobKey(key.assetPath);
      var effectivePath = PhotoImageProviders.resolveEffectivePath(
        key.assetPath,
        preferOriginal: key.preferOriginal,
      );
      if (effectivePath.startsWith(PhotoImageProviders.syncBlobScheme)) {
        await PhotoImageProviders.notifyMissingSyncBlob(
          effectivePath,
          preferOriginal: key.preferOriginal,
        );
        effectivePath = PhotoImageProviders.resolveEffectivePath(
          key.assetPath,
          preferOriginal: key.preferOriginal,
        );
        if (effectivePath.startsWith(PhotoImageProviders.syncBlobScheme)) {
          PaintingBinding.instance.imageCache.evict(key);
          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder);
          final picture = recorder.endRecording();
          try {
            return ImageInfo(
              image: await picture.toImage(1, 1),
              scale: key.scale,
              debugLabel: PhotoImageProviders.pendingSyncImageLabel,
            );
          } finally {
            picture.dispose();
          }
        }
      }
      if (effectivePath.startsWith('assets/')) {
        try {
          buffer = await ui.ImmutableBuffer.fromAsset(effectivePath);
        } catch (_) {
          final data = await rootBundle.load(effectivePath);
          final bytes = data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          );
          buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
        }
      } else {
        if (key.preferOriginal &&
            blobKey != null &&
            !PhotoImageProviders.hasCachedSyncBlobOriginal(blobKey)) {
          PhotoImageProviders.notifyMissingSyncBlob(
            key.assetPath,
            preferOriginal: true,
          );
        }
        final file = File(effectivePath);
        final lengthInBytes = await file.length();
        if (lengthInBytes == 0) {
          throw StateError('$file is empty and cannot be loaded as an image.');
        }
        buffer = await ui.ImmutableBuffer.fromFilePath(effectivePath);
      }

      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final srcWidth = descriptor.width;
      final srcHeight = descriptor.height;
      int? decodeWidth;
      int? decodeHeight;
      if (srcWidth > 0 &&
          srcHeight > 0 &&
          (key.targetWidth != null || key.targetHeight != null)) {
        var scaleFactor = 1.0;
        if (key.targetWidth != null && key.targetWidth! > 0) {
          scaleFactor = math.min(scaleFactor, key.targetWidth! / srcWidth);
        }
        if (key.targetHeight != null && key.targetHeight! > 0) {
          scaleFactor = math.min(scaleFactor, key.targetHeight! / srcHeight);
        }
        if (scaleFactor < 1.0) {
          decodeWidth = math.max(1, (srcWidth * scaleFactor).round());
          decodeHeight = math.max(1, (srcHeight * scaleFactor).round());
        }
      }

      codec = await descriptor.instantiateCodec(
        targetWidth: decodeWidth,
        targetHeight: decodeHeight,
      );
      final frame = await codec.getNextFrame();
      return ImageInfo(
        image: frame.image,
        scale: key.scale,
        debugLabel: 'FirstFrame(${key.assetPath})',
      );
    } catch (_) {
      PaintingBinding.instance.imageCache.evict(key);
      final blobKey = PhotoImageProviders.extractSyncBlobKey(key.assetPath);
      final effectivePath = PhotoImageProviders.resolveEffectivePath(
        key.assetPath,
        preferOriginal: key.preferOriginal,
      );
      if (!effectivePath.startsWith('assets/') &&
          !effectivePath.startsWith(PhotoImageProviders.syncBlobScheme)) {
        final evictedSyncKeys = PhotoImageProviders._evictDiskThumbnailAndCollectSyncKeys(
          sha256: blobKey,
          thumbPath: effectivePath,
        );
        for (final syncKey in evictedSyncKeys) {
          PhotoImageProviders.notifyMissingSyncBlob(
            '${PhotoImageProviders.syncBlobScheme}$syncKey',
            preferOriginal: key.preferOriginal,
          );
        }
      }
      rethrow;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is FirstFrameImageProvider &&
        other.assetPath == assetPath &&
        other.targetWidth == targetWidth &&
        other.targetHeight == targetHeight &&
        other.scale == scale &&
        other.preferOriginal == preferOriginal;
  }

  @override
  int get hashCode =>
      Object.hash(assetPath, targetWidth, targetHeight, scale, preferOriginal);

  @override
  String toString() =>
      '${objectRuntimeType(this, 'FirstFrameImageProvider')}('
      '"$assetPath", targetWidth: $targetWidth, '
      'targetHeight: $targetHeight, scale: $scale, '
      'preferOriginal: $preferOriginal)';
}

/// 具备 `onDisposed` 守卫的单帧图像流完成器：
/// 彻底防止异步首帧解码完成时流已被提前释放（如胶片条快速滑出视口）触发
/// Flutter `OneFrameImageStreamCompleter` 的 `Bad state: Stream has been disposed.` 崩溃，
/// 并同步释放多余的 `ImageInfo` 显存句柄防止泄漏。
class _GuardedOneFrameImageStreamCompleter extends ImageStreamCompleter {
  _GuardedOneFrameImageStreamCompleter(
    Future<ImageInfo> imageFuture, {
    InformationCollector? informationCollector,
  }) {
    unawaited(
      imageFuture.then<void>(
        (ImageInfo image) {
          if (_disposed) {
            image.dispose();
            return;
          }
          setImage(image);
        },
        onError: (Object exception, StackTrace stack) {
          if (_disposed) return;
          reportError(
            context: ErrorDescription('resolving a single-frame image stream'),
            exception: exception,
            stack: stack,
            informationCollector: informationCollector,
            silent: true,
          );
        },
      ),
    );
  }

  bool _disposed = false;

  @override
  void onDisposed() {
    _disposed = true;
    super.onDisposed();
  }
}

/// 磁盘缩略图优先解码器：热路径零同步 `File.existsSync()`，
/// 优先异步解码缓存缩略图；若缩略图已被系统清理或损坏，自动驱逐注册表并无缝回退解码原图。
@immutable
class _DiskThumbnailImageProvider
    extends ImageProvider<_DiskThumbnailImageProvider> {
  const _DiskThumbnailImageProvider({
    required this.thumbPath,
    required this.fallbackPath,
    required this.targetWidth,
    required this.targetHeight,
    this.sha256,
  });

  final String thumbPath;
  final String fallbackPath;
  final int targetWidth;
  final int targetHeight;
  final String? sha256;

  @override
  Future<_DiskThumbnailImageProvider> obtainKey(
    ImageConfiguration configuration,
  ) {
    return SynchronousFuture<_DiskThumbnailImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    _DiskThumbnailImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadCodec(key),
      scale: 1.0,
      debugLabel: 'DiskThumb(${key.thumbPath})',
    );
  }

  Future<ui.Codec> _loadCodec(_DiskThumbnailImageProvider key) async {
    try {
      return await _decodeFileWithFit(
        key.thumbPath,
        targetWidth: key.targetWidth,
        targetHeight: key.targetHeight,
      );
    } catch (_) {
      final evictedThumbSyncKeys =
          PhotoImageProviders._evictDiskThumbnailAndCollectSyncKeys(
        sha256: key.sha256,
        thumbPath: key.thumbPath,
      );
      try {
        return await _decodePathWithFit(
          key.fallbackPath,
          targetWidth: key.targetWidth,
          targetHeight: key.targetHeight,
        );
      } catch (_) {
        PaintingBinding.instance.imageCache.evict(key);
        final evictedFallbackSyncKeys =
            PhotoImageProviders._evictDiskThumbnailAndCollectSyncKeys(
          sha256: key.sha256,
          thumbPath: key.fallbackPath,
        );
        if (!key.fallbackPath.startsWith(PhotoImageProviders.syncBlobScheme)) {
          final allEvictedSyncKeys = <String>{
            ...evictedThumbSyncKeys,
            ...evictedFallbackSyncKeys,
          };
          for (final syncKey in allEvictedSyncKeys) {
            PhotoImageProviders.notifyMissingSyncBlob(
              '${PhotoImageProviders.syncBlobScheme}$syncKey',
            );
          }
        }
        rethrow;
      }
    }
  }

  static Future<ui.Codec> _decodePathWithFit(
    String path, {
    required int targetWidth,
    required int targetHeight,
  }) async {
    if (path.startsWith(PhotoImageProviders.syncBlobScheme)) {
      PhotoImageProviders.notifyMissingSyncBlob(path);
      throw StateError('Sync media blob pending download: $path');
    }
    if (!path.startsWith('assets/')) {
      return _decodeFileWithFit(
        path,
        targetWidth: targetWidth,
        targetHeight: targetHeight,
      );
    }
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    try {
      try {
        buffer = await ui.ImmutableBuffer.fromAsset(path);
      } catch (_) {
        final data = await rootBundle.load(path);
        final bytes = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      }
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      return await _instantiateFitCodec(descriptor, targetWidth, targetHeight);
    } finally {
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  static Future<ui.Codec> _decodeFileWithFit(
    String path, {
    required int targetWidth,
    required int targetHeight,
  }) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    try {
      final file = File(path);
      final lengthInBytes = await file.length();
      if (lengthInBytes == 0) {
        throw StateError('$file is empty and cannot be loaded as an image.');
      }
      buffer = await ui.ImmutableBuffer.fromFilePath(path);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      return await _instantiateFitCodec(descriptor, targetWidth, targetHeight);
    } finally {
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  static Future<ui.Codec> _instantiateFitCodec(
    ui.ImageDescriptor descriptor,
    int targetWidth,
    int targetHeight,
  ) {
    final srcWidth = descriptor.width;
    final srcHeight = descriptor.height;
    int? decodeWidth;
    int? decodeHeight;
    if (srcWidth > 0 && srcHeight > 0) {
      var scaleFactor = 1.0;
      if (targetWidth > 0) {
        scaleFactor = math.min(scaleFactor, targetWidth / srcWidth);
      }
      if (targetHeight > 0) {
        scaleFactor = math.min(scaleFactor, targetHeight / srcHeight);
      }
      if (scaleFactor < 1.0) {
        decodeWidth = math.max(1, (srcWidth * scaleFactor).round());
        decodeHeight = math.max(1, (srcHeight * scaleFactor).round());
      }
    }
    return descriptor.instantiateCodec(
      targetWidth: decodeWidth,
      targetHeight: decodeHeight,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is _DiskThumbnailImageProvider &&
        other.thumbPath == thumbPath &&
        other.fallbackPath == fallbackPath &&
        other.targetWidth == targetWidth &&
        other.targetHeight == targetHeight &&
        other.sha256 == sha256;
  }

  @override
  int get hashCode =>
      Object.hash(thumbPath, fallbackPath, targetWidth, targetHeight, sha256);
}

class PhotoImageProviders {
  PhotoImageProviders._();

  static const int _maximumProviders = 256;
  static const int _maximumThumbEntries = 4096;
  static const String syncBlobScheme = 'sync://blob/';
  static const String pendingSyncImageLabel = 'Sync media pending';
  static final _cache = <(String, int, bool), ImageProvider>{};
  static final _diskThumbProviderCache = <(String, String, int), ImageProvider>{};
  static final Map<String, String> _diskThumbPathBySha256 = <String, String>{};
  static final Map<String, String> _syncBlobThumbPathByKey = <String, String>{};
  static final Map<String, String> _syncBlobOriginalPathByKey =
      <String, String>{};

  /// 当同步解密媒体 Blob 落盘后递增，供关注同步图的视图即时刷新。
  static final ValueNotifier<int> syncBlobRevision = ValueNotifier<int>(0);

  /// 外部桥接层可注册缺失同步媒体按需补拉钩子（兼容旧签名，默认按缩略图档位触发）。
  static void Function(String blobKey)? onMissingSyncBlobRequested;

  /// 外部桥接层可注册带档位信息的缺失同步媒体按需补拉钩子（`preferOriginal == true` 时请求原图）。
  static Future<void> Function(String blobKey, bool preferOriginal)?
      onMissingSyncBlobRequestedWithTier;

  static String? extractSyncBlobKey(String path) {
    final trimmed = path.trim();
    if (!trimmed.startsWith(syncBlobScheme)) return null;
    final key = trimmed.substring(syncBlobScheme.length).trim().toLowerCase();
    return key.isEmpty ? null : key;
  }

  /// 查询指定 `blobKey` 或 `sync://blob/<key>` 是否已在本地缓存原图文件。
  static bool hasCachedSyncBlobOriginal(String blobKeyOrUri) {
    final cleanKey =
        extractSyncBlobKey(blobKeyOrUri) ?? blobKeyOrUri.trim().toLowerCase();
    if (cleanKey.isEmpty) return false;
    final path = _syncBlobOriginalPathByKey[cleanKey];
    return path != null && path.isNotEmpty;
  }

  /// 注册已解密落盘的同步媒体文件路径（`isOriginal == true` 优先级高于缩略图）。
  static void registerSyncBlobFile(
    String blobKeyOrSha,
    String localFilePath, {
    bool isOriginal = false,
  }) {
    final cleanKey = blobKeyOrSha.trim().toLowerCase();
    final cleanPath = localFilePath.trim();
    if (cleanKey.isEmpty || cleanPath.isEmpty) return;
    final map = isOriginal ? _syncBlobOriginalPathByKey : _syncBlobThumbPathByKey;
    final previousPath = map.remove(cleanKey);
    final previousThumbPath = _syncBlobThumbPathByKey[cleanKey];
    if (map.length >= _maximumThumbEntries) {
      map.remove(map.keys.first);
    }
    map[cleanKey] = cleanPath;
    if (!isOriginal) {
      registerDiskThumbnail(cleanKey, cleanPath);
    }
    final virtualUri = '$syncBlobScheme$cleanKey';
    bool matchesEntryPath(String candidate) {
      if (candidate == cleanPath) return true;
      if (previousPath != null && candidate == previousPath) return true;
      if (isOriginal &&
          previousThumbPath != null &&
          candidate == previousThumbPath) {
        return true;
      }
      return candidate.trim().toLowerCase() == virtualUri;
    }

    _cache.removeWhere((k, _) => matchesEntryPath(k.$1));
    _diskThumbProviderCache.removeWhere(
      (k, _) => matchesEntryPath(k.$1) || matchesEntryPath(k.$2),
    );
    try {
      final imageCache = PaintingBinding.instance.imageCache;
      imageCache.evict(FileImage(File(cleanPath)));
      imageCache.evict(FileImage(File(virtualUri)));
      if (previousPath != null && previousPath != cleanPath) {
        imageCache.evict(FileImage(File(previousPath)));
      }
      if (isOriginal &&
          previousThumbPath != null &&
          previousThumbPath != cleanPath) {
        imageCache.evict(FileImage(File(previousThumbPath)));
      }
    } catch (_) {
      // 无 WidgetsBinding 的纯 Dart 环境下安全忽略。
    }
    syncBlobRevision.value += 1;
  }

  static String? cachedSyncBlobPath(
    String blobKeyOrSha, {
    bool preferOriginal = false,
  }) {
    final cleanKey = blobKeyOrSha.trim().toLowerCase();
    if (cleanKey.isEmpty) return null;
    if (preferOriginal) {
      return _syncBlobOriginalPathByKey[cleanKey] ??
          _syncBlobThumbPathByKey[cleanKey] ??
          _diskThumbPathBySha256[cleanKey];
    }
    return _syncBlobThumbPathByKey[cleanKey] ??
        _syncBlobOriginalPathByKey[cleanKey] ??
        _diskThumbPathBySha256[cleanKey];
  }

  /// 将虚拟 `sync://blob/<key>` 解析为真实本地已缓存文件路径；未落盘时返回原 URI。
  static String resolveEffectivePath(
    String rawPath, {
    bool preferOriginal = false,
  }) {
    final blobKey = extractSyncBlobKey(rawPath);
    if (blobKey == null) return rawPath;
    final resolved = cachedSyncBlobPath(
      blobKey,
      preferOriginal: preferOriginal,
    );
    return (resolved != null && resolved.isNotEmpty) ? resolved : rawPath;
  }

  static Future<void> notifyMissingSyncBlob(
    String virtualUri, {
    bool preferOriginal = false,
  }) async {
    final key = extractSyncBlobKey(virtualUri);
    if (key == null) return;
    onMissingSyncBlobRequested?.call(key);
    await onMissingSyncBlobRequestedWithTier?.call(key, preferOriginal);
  }

  static void registerDiskThumbnail(String sha256, String thumbPath) {
    final normalizedKey = sha256.trim().toLowerCase();
    final normalizedPath = thumbPath.trim();
    if (normalizedKey.isEmpty || normalizedPath.isEmpty) return;
    _diskThumbPathBySha256.remove(normalizedKey);
    if (_diskThumbPathBySha256.length >= _maximumThumbEntries) {
      _diskThumbPathBySha256.remove(_diskThumbPathBySha256.keys.first);
    }
    _diskThumbPathBySha256[normalizedKey] = normalizedPath;
  }

  static String? cachedDiskThumbnailPath(String? sha256) {
    if (sha256 == null) return null;
    final normalizedKey = sha256.trim().toLowerCase();
    if (normalizedKey.isEmpty) return null;
    final existing = _diskThumbPathBySha256.remove(normalizedKey);
    if (existing == null) return null;
    _diskThumbPathBySha256[normalizedKey] = existing;
    return existing;
  }

  /// 磁盘缩略图或同步缓存图读取失败、外部清理时，同步驱逐磁盘缩略图与同步图路径映射及关联 Provider 缓存，
  /// 确保本地同步缓存图损坏或被清理后能重新触发 `notifyMissingSyncBlob` 补拉。
  static void evictDiskThumbnail({String? sha256, String? thumbPath}) {
    _evictDiskThumbnailAndCollectSyncKeys(
      sha256: sha256,
      thumbPath: thumbPath,
    );
  }

  static Set<String> _evictDiskThumbnailAndCollectSyncKeys({
    String? sha256,
    String? thumbPath,
  }) {
    final evictedSyncKeys = <String>{};
    final evictedPaths = <String>{};
    final evictedVirtualUrisLower = <String>{};

    final rawSha = sha256?.trim();
    final normalizedSha = rawSha != null && rawSha.isNotEmpty
        ? (extractSyncBlobKey(rawSha) ?? rawSha.toLowerCase())
        : null;
    if (normalizedSha != null && normalizedSha.isNotEmpty) {
      final removedDisk = _diskThumbPathBySha256.remove(normalizedSha);
      if (removedDisk != null && removedDisk.isNotEmpty) {
        evictedPaths.add(removedDisk);
      }
      final removedSyncThumb = _syncBlobThumbPathByKey.remove(normalizedSha);
      if (removedSyncThumb != null && removedSyncThumb.isNotEmpty) {
        evictedSyncKeys.add(normalizedSha);
        evictedPaths.add(removedSyncThumb);
      }
      final removedSyncOriginal =
          _syncBlobOriginalPathByKey.remove(normalizedSha);
      if (removedSyncOriginal != null && removedSyncOriginal.isNotEmpty) {
        evictedSyncKeys.add(normalizedSha);
        evictedPaths.add(removedSyncOriginal);
      }
      evictedVirtualUrisLower.add('$syncBlobScheme$normalizedSha');
    }

    final normalizedPath = thumbPath?.trim();
    if (normalizedPath != null && normalizedPath.isNotEmpty) {
      evictedPaths.add(normalizedPath);
      final pathSyncKey = extractSyncBlobKey(normalizedPath);
      if (pathSyncKey != null && pathSyncKey.isNotEmpty) {
        evictedVirtualUrisLower.add('$syncBlobScheme$pathSyncKey');
      }
      _diskThumbPathBySha256.removeWhere((_, path) => path == normalizedPath);
      _syncBlobThumbPathByKey.removeWhere((key, path) {
        if (path == normalizedPath) {
          evictedSyncKeys.add(key);
          evictedVirtualUrisLower.add('$syncBlobScheme$key');
          return true;
        }
        return false;
      });
      _syncBlobOriginalPathByKey.removeWhere((key, path) {
        if (path == normalizedPath) {
          evictedSyncKeys.add(key);
          evictedVirtualUrisLower.add('$syncBlobScheme$key');
          return true;
        }
        return false;
      });
    }

    if (evictedPaths.isNotEmpty || evictedVirtualUrisLower.isNotEmpty) {
      bool matchesEvicted(String candidate) {
        if (evictedPaths.contains(candidate)) return true;
        if (evictedVirtualUrisLower.isNotEmpty &&
            evictedVirtualUrisLower.contains(candidate.trim().toLowerCase())) {
          return true;
        }
        return false;
      }

      _diskThumbProviderCache.removeWhere(
        (key, _) => matchesEvicted(key.$1) || matchesEvicted(key.$2),
      );
      _cache.removeWhere((key, _) => matchesEvicted(key.$1));
    }

    return evictedSyncKeys;
  }

  static ImageProvider<Object> resolveBase(
    String path, {
    bool preferOriginal = false,
  }) {
    final blobKey = extractSyncBlobKey(path);
    final effective = resolveEffectivePath(
      path,
      preferOriginal: preferOriginal,
    );
    if (effective.startsWith('assets/')) {
      return AssetImage(effective);
    }
    if (effective.startsWith(syncBlobScheme)) {
      return FirstFrameImageProvider(effective, preferOriginal: preferOriginal);
    }
    if (preferOriginal &&
        blobKey != null &&
        !hasCachedSyncBlobOriginal(blobKey)) {
      notifyMissingSyncBlob(path, preferOriginal: true);
    }
    return FileImage(File(effective));
  }

  static const List<int> microGridBuckets = <int>[240, 360, 480];

  /// 平板高密度 5–12 列微网格离散降采样像素桶，避免 6/8 列同屏解码击穿 `ImageCache`。
  static const List<int> denseMicroGridBuckets = <int>[160, 200, 240, 320];

  /// V10.0 共享标准网格离散像素解码桶：
  /// - 2/3/4 列（或未传 [columns]）严格收敛到 `[240, 360, 480]`，切列与双指缩放 100% 命中缓存零回归；
  /// - 平板 6/8 列（`columns >= 5`）自动收敛到高密度降采样桶 `[160, 200, 240, 320]`，防止内存击穿 `ImageCache`。
  static int microGridBucketWidth(
    double logicalScreenWidth,
    double devicePixelRatio, {
    int? columns,
  }) {
    final width = logicalScreenWidth.isNaN || devicePixelRatio.isNaN
        ? 0.0
        : logicalScreenWidth * devicePixelRatio;
    final safeWidth = width.isNaN || !width.isFinite || width < 0.0
        ? 0.0
        : width;
    if (columns != null && columns >= 5) {
      final int effectiveColumns = columns.clamp(5, 12);
      final double rawDense = (safeWidth / effectiveColumns) * 1.1;
      for (final bucket in denseMicroGridBuckets) {
        if (rawDense <= bucket) return bucket;
      }
      return denseMicroGridBuckets.last;
    }
    final double raw = safeWidth / 3.0;
    for (final bucket in microGridBuckets) {
      if (raw <= bucket) return bucket;
    }
    return microGridBuckets.last;
  }

  static int _resolveWidthForTier(
    PhotoDecodeTier tier,
    double logicalScreenWidth,
    double devicePixelRatio, {
    int? columns,
  }) {
    if (tier == PhotoDecodeTier.microGrid) {
      return microGridBucketWidth(
        logicalScreenWidth,
        devicePixelRatio,
        columns: columns,
      );
    }
    final width = logicalScreenWidth.isNaN || devicePixelRatio.isNaN
        ? 0.0
        : logicalScreenWidth * devicePixelRatio;
    final safeWidth = width.isNaN || !width.isFinite || width < 0.0
        ? 0.0
        : width;
    if (tier == PhotoDecodeTier.viewerFit) {
      final double maxCap = logicalScreenWidth >= 600.0 ? 1600.0 : 1280.0;
      return (safeWidth * 1.0).clamp(720.0, maxCap).round();
    }
    final (scale, minimum, maximum) = switch (tier) {
      PhotoDecodeTier.microGrid => (1 / 3, 240.0, 480.0),
      PhotoDecodeTier.editorialCard => (1.0, 480.0, 1080.0),
      PhotoDecodeTier.polaroidStage => (0.5, 520.0, 960.0),
      PhotoDecodeTier.fullHero => (1.0, 720.0, 1440.0),
      PhotoDecodeTier.viewerFit => (1.0, 720.0, 1600.0),
      PhotoDecodeTier.fullZoomable => (2.2, 1080.0, 2600.0),
    };
    return (safeWidth * scale).clamp(minimum, maximum).round();
  }

  static bool _tierPrefersOriginal(PhotoDecodeTier tier) =>
      tier == PhotoDecodeTier.fullHero ||
      tier == PhotoDecodeTier.viewerFit ||
      tier == PhotoDecodeTier.fullZoomable;

  static ImageProvider _provider(
    String assetPath,
    int width, {
    bool firstFrameOnly = false,
    bool preferOriginal = false,
  }) {
    final blobKey = extractSyncBlobKey(assetPath);
    final effectivePath = resolveEffectivePath(
      assetPath,
      preferOriginal: preferOriginal,
    );
    // Resolve pending blobs before opening a file and leave them out of the LRU.
    if (effectivePath.startsWith(syncBlobScheme)) {
      return FirstFrameImageProvider(
        effectivePath,
        targetWidth: width,
        targetHeight: width * 2,
        preferOriginal: preferOriginal,
      );
    }
    if (preferOriginal &&
        blobKey != null &&
        !hasCachedSyncBlobOriginal(blobKey)) {
      notifyMissingSyncBlob(assetPath, preferOriginal: true);
    }
    final key = (effectivePath, width, firstFrameOnly);
    final existing = _cache.remove(key);
    if (existing != null) {
      _cache[key] = existing;
      return existing;
    }
    final ImageProvider provider = firstFrameOnly
        ? FirstFrameImageProvider(
            effectivePath,
            targetWidth: width,
            targetHeight: width * 2,
            preferOriginal: preferOriginal,
          )
        : ResizeImage(
            resolveBase(effectivePath, preferOriginal: preferOriginal),
            width: width,
            height: width * 2,
            policy: ResizeImagePolicy.fit,
          );
    if (_cache.length >= _maximumProviders) _cache.remove(_cache.keys.first);
    _cache[key] = provider;
    return provider;
  }

  static void clearProviderCache({bool clearImageCache = false}) {
    _cache.clear();
    _diskThumbProviderCache.clear();
    _diskThumbPathBySha256.clear();
    _syncBlobThumbPathByKey.clear();
    _syncBlobOriginalPathByKey.clear();
    if (clearImageCache) {
      try {
        final imageCache = PaintingBinding.instance.imageCache;
        imageCache.clear();
        imageCache.clearLiveImages();
      } catch (_) {
        // 无 WidgetsBinding 的纯 Dart 环境下安全忽略。
      }
    }
  }

  static ImageProvider forTier(
    String assetPath, {
    required PhotoDecodeTier tier,
    required double logicalScreenWidth,
    required double devicePixelRatio,
    int? columns,
  }) => _provider(
    assetPath,
    _resolveWidthForTier(
      tier,
      logicalScreenWidth,
      devicePixelRatio,
      columns: columns,
    ),
    preferOriginal: _tierPrefersOriginal(tier),
  );

  /// 网格与叠牌封面专用：当 [isAnimated] 为 true 时强制走 [FirstFrameImageProvider]
  /// 锁定首帧静图并纳入 LRU 缓存；静态图在中/小图档位若命中内存注册的磁盘缩略图（零同步 stat IO）
  /// 则优先异步读取磁盘缩略图并在失效时自动驱逐回退原图，否则零回归走原图 [ResizeImage]。
  static ImageProvider stillForTier(
    String assetPath, {
    required PhotoDecodeTier tier,
    required double logicalScreenWidth,
    required double devicePixelRatio,
    bool isAnimated = false,
    String? diskThumbnailPath,
    String? sha256,
    int? columns,
  }) {
    final width = _resolveWidthForTier(
      tier,
      logicalScreenWidth,
      devicePixelRatio,
      columns: columns,
    );
    final bool preferOriginal = _tierPrefersOriginal(tier);
    final effectiveAssetPath = resolveEffectivePath(
      assetPath,
      preferOriginal: preferOriginal,
    );
    if (!isAnimated) {
      final preferredThumb = _resolvePreferredDiskThumbPath(
        tier: tier,
        diskThumbnailPath: diskThumbnailPath,
        sha256: sha256 ?? extractSyncBlobKey(assetPath),
      );
      if (preferredThumb != null && preferredThumb != effectiveAssetPath) {
        return _diskThumbProvider(
          thumbPath: preferredThumb,
          fallbackPath: effectiveAssetPath,
          width: width,
          sha256: sha256 ?? extractSyncBlobKey(assetPath),
        );
      }
      return _provider(
        assetPath,
        width,
        preferOriginal: preferOriginal,
      );
    }
    return _provider(
      assetPath,
      width,
      firstFrameOnly: true,
      preferOriginal: preferOriginal,
    );
  }

  static ImageProvider _diskThumbProvider({
    required String thumbPath,
    required String fallbackPath,
    required int width,
    String? sha256,
  }) {
    final key = (thumbPath, fallbackPath, width);
    final existing = _diskThumbProviderCache.remove(key);
    if (existing != null) {
      _diskThumbProviderCache[key] = existing;
      return existing;
    }
    final provider = _DiskThumbnailImageProvider(
      thumbPath: thumbPath,
      fallbackPath: fallbackPath,
      targetWidth: width,
      targetHeight: width * 2,
      sha256: sha256,
    );
    if (_diskThumbProviderCache.length >= _maximumProviders) {
      _diskThumbProviderCache.remove(_diskThumbProviderCache.keys.first);
    }
    _diskThumbProviderCache[key] = provider;
    return provider;
  }

  static String? _resolvePreferredDiskThumbPath({
    required PhotoDecodeTier tier,
    String? diskThumbnailPath,
    String? sha256,
  }) {
    final bool eligibleTier =
        tier == PhotoDecodeTier.microGrid ||
        tier == PhotoDecodeTier.editorialCard ||
        tier == PhotoDecodeTier.polaroidStage;
    if (!eligibleTier) {
      return null;
    }
    final normalizedSha = sha256?.trim().toLowerCase();
    final explicit = diskThumbnailPath?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      if (normalizedSha != null && normalizedSha.isNotEmpty) {
        registerDiskThumbnail(normalizedSha, explicit);
      }
      if (!explicit.startsWith('assets/')) {
        return explicit;
      }
    }
    if (normalizedSha != null && normalizedSha.isNotEmpty) {
      final cached = cachedDiskThumbnailPath(normalizedSha);
      if (cached != null &&
          cached.isNotEmpty &&
          !cached.startsWith('assets/')) {
        return cached;
      }
    }
    return null;
  }

  /// V10.0 共享标准网格缩略图入口：
  /// 传入整屏 [logicalScreenWidth] 与 [devicePixelRatio]，在 2 列 / 3 列 / 4 列及月视图之间
  /// 100% 复用同一离散标准像素桶，彻底消除双指段落缩放切列时的重解码卡顿与闪烁；
  /// 传入平板高密度 [columns]（>= 5）时自动降采样以保护 `ImageCache` 预算。
  static ImageProvider sharedGridTile(
    String assetPath, {
    required double logicalScreenWidth,
    required double devicePixelRatio,
    bool isAnimated = false,
    String? diskThumbnailPath,
    String? sha256,
    int? columns,
  }) => stillForTier(
    assetPath,
    tier: PhotoDecodeTier.microGrid,
    logicalScreenWidth: logicalScreenWidth,
    devicePixelRatio: devicePixelRatio,
    isAnimated: isAnimated,
    diskThumbnailPath: diskThumbnailPath,
    sha256: sha256,
    columns: columns,
  );

  static ImageProvider thumbnail(String assetPath, {required int cacheWidth}) =>
      _provider(assetPath, cacheWidth.clamp(240, 1200));

  static ImageProvider cover(String assetPath, {required int cacheWidth}) =>
      _provider(assetPath, cacheWidth.clamp(600, 1800));

  /// 为平板/大屏动态设置全局 `ImageCache` 预算，减少 6/8 列同时在屏时的纹理反复淘汰重载。
  static void configureImageCacheBudget({required bool isTablet}) {
    try {
      final imageCache = PaintingBinding.instance.imageCache;
      if (isTablet) {
        if (imageCache.maximumSizeBytes < 200 * 1024 * 1024) {
          imageCache.maximumSizeBytes = 200 * 1024 * 1024;
        }
        if (imageCache.maximumSize < 400) {
          imageCache.maximumSize = 400;
        }
      }
    } catch (_) {
      // 无 WidgetsBinding 的纯 Dart 测试环境下安全忽略。
    }
  }

  /// 1x 看图与邻页预热默认档位（V11.2）：走 [PhotoDecodeTier.viewerFit]（平板上限 1600 / 手机 1280），
  /// 将单张纹理显存降低 60%+；双指缩放超过 1.35x 时按需升档 [fullZoomable]。
  static ImageProvider fullScreen(
    String assetPath, {
    required double logicalScreenWidth,
    required double devicePixelRatio,
  }) => forTier(
    assetPath,
    tier: PhotoDecodeTier.viewerFit,
    logicalScreenWidth: logicalScreenWidth,
    devicePixelRatio: devicePixelRatio,
  );

  /// 双指高清放大（`scale > 1.35`）专用高分辨率档位（`fullZoomable`，最高 2600px）。
  static ImageProvider fullZoomable(
    String assetPath, {
    required double logicalScreenWidth,
    required double devicePixelRatio,
  }) => forTier(
    assetPath,
    tier: PhotoDecodeTier.fullZoomable,
    logicalScreenWidth: logicalScreenWidth,
    devicePixelRatio: devicePixelRatio,
  );

  /// 全屏暂停动图、Hero 转场或明信片导出专用首帧静图入口。
  static ImageProvider stillFullScreen(
    String assetPath, {
    required double logicalScreenWidth,
    required double devicePixelRatio,
    PhotoDecodeTier tier = PhotoDecodeTier.viewerFit,
  }) => _provider(
    assetPath,
    _resolveWidthForTier(
      tier,
      logicalScreenWidth,
      devicePixelRatio,
    ),
    firstFrameOnly: true,
    preferOriginal: true,
  );
}
