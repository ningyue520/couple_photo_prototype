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
    maxCount.clamp(0, album.photos.length),
  );

  static Future<void> warmupPolaroidTheater(
    BuildContext context,
    AlbumModel album,
  ) => _warmup(
    context,
    album,
    PhotoDecodeTier.polaroidStage,
    album.photos.length,
  );

  static Future<void> _warmup(
    BuildContext context,
    AlbumModel album,
    PhotoDecodeTier tier,
    int count,
  ) async {
    if (!context.mounted || count == 0) return;
    final media = MediaQuery.maybeOf(context);
    final width = media?.size.width ?? 0;
    final ratio = media?.devicePixelRatio ?? 1;
    final scheduler = SchedulerBinding.instance;
    for (var index = 0; index < count; index++) {
      if (!context.mounted) return;
      final provider = PhotoImageProviders.forTier(
        album.photos[index].assetPath,
        tier: tier,
        logicalScreenWidth: width,
        devicePixelRatio: ratio,
      );
      Future<void> cacheOne() async {
        if (!context.mounted) return;
        await precacheImage(
          provider,
          context,
          onError: (exception, stackTrace) {},
        );
      }

      // Priority.idle is starved whenever a Ticker (e.g. SilkShaderCanvas) is active
      // and spins Timer.run in Flutter's scheduler; yield to endOfFrame instead.
      if (scheduler.transientCallbackCount == 0) {
        await scheduler.scheduleTask(cacheOne, Priority.idle);
      } else {
        await scheduler.endOfFrame;
        await cacheOne();
      }
      if (!context.mounted) return;
      if (index + 1 < count) await scheduler.endOfFrame;
    }
  }
}
