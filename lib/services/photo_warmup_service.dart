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
  );

  static Future<void> warmupPolaroidTheater(
    BuildContext context,
    AlbumModel album, {
    int startingIndex = 0,
    int count = 2,
    PhotoDecodeTier tier = PhotoDecodeTier.polaroidStage,
    bool Function()? isCurrent,
  }) => _warmup(
    context,
    album,
    tier,
    startingIndex.clamp(0, album.photos.length),
    count.clamp(0, album.photos.length),
    isCurrent: isCurrent,
  );

  static Future<void> _warmup(
    BuildContext context,
    AlbumModel album,
    PhotoDecodeTier tier,
    int startingIndex,
    int count, {
    bool Function()? isCurrent,
  }) async {
    if (!context.mounted || count == 0) return;
    final media = MediaQuery.maybeOf(context);
    final width = media?.size.width ?? 0;
    final ratio = media?.devicePixelRatio ?? 1;
    final scheduler = SchedulerBinding.instance;
    final end = (startingIndex + count).clamp(0, album.photos.length);
    for (var index = startingIndex; index < end; index++) {
      if (!context.mounted || !(isCurrent?.call() ?? true)) return;
      final provider = PhotoImageProviders.forTier(
        album.photos[index].assetPath,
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
