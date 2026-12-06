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
  });

  final String assetPath;
  final int? targetWidth;
  final int? targetHeight;
  final double scale;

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
    return OneFrameImageStreamCompleter(
      _loadFirstFrame(key),
      informationCollector: collector,
    );
  }

  Future<ImageInfo> _loadFirstFrame(FirstFrameImageProvider key) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      if (key.assetPath.startsWith('assets/')) {
        try {
          buffer = await ui.ImmutableBuffer.fromAsset(key.assetPath);
        } catch (_) {
          final data = await rootBundle.load(key.assetPath);
          final bytes = data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          );
          buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
        }
      } else {
        final file = File(key.assetPath);
        final lengthInBytes = await file.length();
        if (lengthInBytes == 0) {
          throw StateError('$file is empty and cannot be loaded as an image.');
        }
        buffer = await ui.ImmutableBuffer.fromFilePath(key.assetPath);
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
        other.scale == scale;
  }

  @override
  int get hashCode => Object.hash(assetPath, targetWidth, targetHeight, scale);

  @override
  String toString() =>
      '${objectRuntimeType(this, 'FirstFrameImageProvider')}('
      '"$assetPath", targetWidth: $targetWidth, '
      'targetHeight: $targetHeight, scale: $scale)';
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
      PhotoImageProviders.evictDiskThumbnail(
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
        rethrow;
      }
    }
  }

  static Future<ui.Codec> _decodePathWithFit(
    String path, {
    required int targetWidth,
    required int targetHeight,
  }) async {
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
  static final _cache = <(String, int, bool), ImageProvider>{};
  static final _diskThumbProviderCache = <(String, String, int), ImageProvider>{};
  static final Map<String, String> _diskThumbPathBySha256 = <String, String>{};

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

  /// 磁盘缩略图读取失败或外部清理时驱逐内存注册表与关联 Provider 缓存，后续自动回退原图。
  static void evictDiskThumbnail({String? sha256, String? thumbPath}) {
    final normalizedSha = sha256?.trim().toLowerCase();
    if (normalizedSha != null && normalizedSha.isNotEmpty) {
      _diskThumbPathBySha256.remove(normalizedSha);
    }
    final normalizedPath = thumbPath?.trim();
    if (normalizedPath != null && normalizedPath.isNotEmpty) {
      _diskThumbPathBySha256.removeWhere((_, path) => path == normalizedPath);
      _diskThumbProviderCache.removeWhere(
        (key, _) => key.$1 == normalizedPath,
      );
      _cache.removeWhere((key, _) => key.$1 == normalizedPath);
    }
  }

  static ImageProvider<Object> resolveBase(String path) {
    if (path.startsWith('assets/')) {
      return AssetImage(path);
    }
    return FileImage(File(path));
  }

  static const List<int> microGridBuckets = <int>[240, 360, 480];

  /// V10.0 共享标准网格离散像素解码桶：
  /// 无论 2 列 / 3 列 / 4 列或轻微屏幕宽差异，均收敛到标准离散桶 `[240, 360, 480]`，
  /// 切列与连续双指段落缩放时 100% 命中同一解码缓存键，根治重解码闪烁与掉帧。
  static int microGridBucketWidth(
    double logicalScreenWidth,
    double devicePixelRatio,
  ) {
    final width = logicalScreenWidth.isNaN || devicePixelRatio.isNaN
        ? 0.0
        : logicalScreenWidth * devicePixelRatio;
    final safeWidth = width.isNaN || !width.isFinite || width < 0.0
        ? 0.0
        : width;
    final double raw = safeWidth / 3.0;
    for (final bucket in microGridBuckets) {
      if (raw <= bucket) return bucket;
    }
    return microGridBuckets.last;
  }

  static int _resolveWidthForTier(
    PhotoDecodeTier tier,
    double logicalScreenWidth,
    double devicePixelRatio,
  ) {
    if (tier == PhotoDecodeTier.microGrid) {
      return microGridBucketWidth(logicalScreenWidth, devicePixelRatio);
    }
    final width = logicalScreenWidth.isNaN || devicePixelRatio.isNaN
        ? 0.0
        : logicalScreenWidth * devicePixelRatio;
    final safeWidth = width.isNaN || !width.isFinite || width < 0.0
        ? 0.0
        : width;
    final (scale, minimum, maximum) = switch (tier) {
      PhotoDecodeTier.microGrid => (1 / 3, 240.0, 480.0),
      PhotoDecodeTier.editorialCard => (1.0, 480.0, 1080.0),
      PhotoDecodeTier.polaroidStage => (0.5, 520.0, 960.0),
      PhotoDecodeTier.fullHero => (1.0, 720.0, 1440.0),
      PhotoDecodeTier.fullZoomable => (2.2, 1080.0, 2600.0),
    };
    return (safeWidth * scale).clamp(minimum, maximum).round();
  }

  static ImageProvider _provider(
    String assetPath,
    int width, {
    bool firstFrameOnly = false,
  }) {
    final key = (assetPath, width, firstFrameOnly);
    final existing = _cache.remove(key);
    if (existing != null) {
      _cache[key] = existing;
      return existing;
    }
    final ImageProvider provider = firstFrameOnly
        ? FirstFrameImageProvider(
            assetPath,
            targetWidth: width,
            targetHeight: width * 2,
          )
        : ResizeImage(
            resolveBase(assetPath),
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
  }) => _provider(
    assetPath,
    _resolveWidthForTier(tier, logicalScreenWidth, devicePixelRatio),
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
  }) {
    final width = _resolveWidthForTier(
      tier,
      logicalScreenWidth,
      devicePixelRatio,
    );
    if (!isAnimated) {
      final preferredThumb = _resolvePreferredDiskThumbPath(
        tier: tier,
        diskThumbnailPath: diskThumbnailPath,
        sha256: sha256,
      );
      if (preferredThumb != null && preferredThumb != assetPath) {
        return _diskThumbProvider(
          thumbPath: preferredThumb,
          fallbackPath: assetPath,
          width: width,
          sha256: sha256,
        );
      }
      return _provider(assetPath, width);
    }
    return _provider(assetPath, width, firstFrameOnly: true);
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
  /// 100% 复用同一离散标准像素桶，彻底消除双指段落缩放切列时的重解码卡顿与闪烁。
  static ImageProvider sharedGridTile(
    String assetPath, {
    required double logicalScreenWidth,
    required double devicePixelRatio,
    bool isAnimated = false,
    String? diskThumbnailPath,
    String? sha256,
  }) => stillForTier(
    assetPath,
    tier: PhotoDecodeTier.microGrid,
    logicalScreenWidth: logicalScreenWidth,
    devicePixelRatio: devicePixelRatio,
    isAnimated: isAnimated,
    diskThumbnailPath: diskThumbnailPath,
    sha256: sha256,
  );

  static ImageProvider thumbnail(String assetPath, {required int cacheWidth}) =>
      _provider(assetPath, cacheWidth.clamp(240, 1200));

  static ImageProvider cover(String assetPath, {required int cacheWidth}) =>
      _provider(assetPath, cacheWidth.clamp(600, 1800));

  static ImageProvider fullScreen(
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
  }) => _provider(
    assetPath,
    _resolveWidthForTier(
      PhotoDecodeTier.fullZoomable,
      logicalScreenWidth,
      devicePixelRatio,
    ),
    firstFrameOnly: true,
  );
}
