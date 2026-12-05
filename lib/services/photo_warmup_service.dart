import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../models/album_model.dart';
import '../utils/image_providers.dart';

class PhotoWarmupService {
  PhotoWarmupService._();

  static void configureImageCache() {
    final cache = PaintingBinding.instance.imageCache;
    cache.maximumSize = 120;
    cache.maximumSizeBytes = 180 << 20;
  }

  /// 按设备内存档位（low / mid / high）动态配置 Flutter ImageCache 上限，
  /// 避免低内存设备因解码缓存膨胀触发 LMK。
  static void configureImageCacheForTier(String tier) {
    final cache = PaintingBinding.instance.imageCache;
    switch (tier.trim().toLowerCase()) {
      case 'low':
        cache.maximumSize = 80;
        cache.maximumSizeBytes = 96 << 20;
      case 'high':
        cache.maximumSize = 150;
        cache.maximumSizeBytes = 220 << 20;
      case 'mid':
      default:
        cache.maximumSize = 120;
        cache.maximumSizeBytes = 160 << 20;
    }
  }

  static Future<void> warmupEditorialBatch(
    BuildContext context,
    AlbumModel album, {
    int maxCount = 5,
  }) => _warmup(
    context,
    album,
    PhotoDecodeTier.editorialCard,
    0,
    maxCount.clamp(0, album.photos.length),
    stillForAnimated: true,
    logicalWidthScale: 0.92,
  );

  /// 针对任意照片切片在帧空闲期低优预热（用于时间线、看图邻近窗口，消除快速猛滑闪烁）。
  static Future<void> warmupPhotoSlice(
    BuildContext context,
    List<PhotoItem> photos, {
    required PhotoDecodeTier tier,
    double? itemLogicalWidth,
    bool stillForAnimated = true,
    bool Function()? isCurrent,
  }) async {
    if (!context.mounted || photos.isEmpty) return;
    final media = MediaQuery.maybeOf(context);
    final width = itemLogicalWidth ?? (media?.size.width ?? 0);
    final ratio = media?.devicePixelRatio ?? 1;
    final scheduler = SchedulerBinding.instance;
    for (var i = 0; i < photos.length; i++) {
      if (!context.mounted || !(isCurrent?.call() ?? true)) return;
      final photo = photos[i];
      final provider = stillForAnimated
          ? PhotoImageProviders.stillForTier(
              photo.assetPath,
              tier: tier,
              logicalScreenWidth: width,
              devicePixelRatio: ratio,
              isAnimated: photo.isAnimatedImage,
              sha256: photo.sha256,
            )
          : PhotoImageProviders.forTier(
              photo.assetPath,
              tier: tier,
              logicalScreenWidth: width,
              devicePixelRatio: ratio,
            );
      await Future<void>.delayed(Duration.zero);
      if (!context.mounted || !(isCurrent?.call() ?? true)) return;
      if (scheduler.transientCallbackCount != 0 ||
          scheduler.schedulerPhase != SchedulerPhase.idle) {
        await scheduler.endOfFrame;
        if (!context.mounted || !(isCurrent?.call() ?? true)) return;
      }
      await precacheImage(
        provider,
        context,
        onError: (exception, stackTrace) {},
      );
      if (i + 1 < photos.length) {
        await scheduler.endOfFrame;
      }
    }
  }

  static Future<void> warmupPolaroidTheater(
    BuildContext context,
    AlbumModel album, {
    int startingIndex = 0,
    int count = 2,
    PhotoDecodeTier tier = PhotoDecodeTier.polaroidStage,
    bool Function()? isCurrent,
    bool stillForAnimated = false,
  }) => _warmup(
    context,
    album,
    tier,
    startingIndex.clamp(0, album.photos.length),
    count.clamp(0, album.photos.length),
    isCurrent: isCurrent,
    stillForAnimated: stillForAnimated,
  );

  static Future<void> _warmup(
    BuildContext context,
    AlbumModel album,
    PhotoDecodeTier tier,
    int startingIndex,
    int count, {
    bool Function()? isCurrent,
    bool stillForAnimated = false,
    double logicalWidthScale = 1.0,
  }) async {
    if (!context.mounted || count == 0) return;
    final media = MediaQuery.maybeOf(context);
    final width = (media?.size.width ?? 0) * logicalWidthScale;
    final ratio = media?.devicePixelRatio ?? 1;
    final scheduler = SchedulerBinding.instance;
    final end = (startingIndex + count).clamp(0, album.photos.length);
    for (var index = startingIndex; index < end; index++) {
      if (!context.mounted || !(isCurrent?.call() ?? true)) return;
      final photo = album.photos[index];
      final provider = stillForAnimated
          ? PhotoImageProviders.stillForTier(
              photo.assetPath,
              tier: tier,
              logicalScreenWidth: width,
              devicePixelRatio: ratio,
              isAnimated: photo.isAnimatedImage,
              sha256: photo.sha256,
            )
          : PhotoImageProviders.forTier(
              photo.assetPath,
              tier: tier,
              logicalScreenWidth: width,
              devicePixelRatio: ratio,
            );
      Future<void> cacheOne() async {
        if (!context.mounted || !(isCurrent?.call() ?? true)) return;
        await precacheImage(
          provider,
          context,
          onError: (exception, stackTrace) {},
        );
      }

      // Yield without an idle-priority task, which can starve during animation.
      await Future<void>.delayed(Duration.zero);
      if (!context.mounted || !(isCurrent?.call() ?? true)) return;
      if (scheduler.transientCallbackCount != 0 ||
          scheduler.schedulerPhase != SchedulerPhase.idle) {
        await scheduler.endOfFrame;
        if (!context.mounted || !(isCurrent?.call() ?? true)) return;
      }
      await cacheOne();
      if (!context.mounted || !(isCurrent?.call() ?? true)) return;
      if (index + 1 < end) {
        await scheduler.endOfFrame;
        if (!context.mounted || !(isCurrent?.call() ?? true)) return;
      }
    }
  }
}
