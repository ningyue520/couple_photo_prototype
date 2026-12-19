import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart';

import '../models/album_model.dart';
import '../utils/image_providers.dart';
import 'media_import_service.dart';

/// 列表滚动速度分层（用于自适应控制预热节奏，消除高速甩滑解码抢占）。
enum ScrollVelocityTier {
  /// 静止或极慢微调：全速低优预热邻近窗口。
  idle,

  /// 平滑浏览：保持温和按帧预热。
  smooth,

  /// 高速甩滑：立即暂停昂贵预热解码，减速瞬间恢复。
  fastFling,
}

/// 内存压力分级（对应系统 `didHaveMemoryPressure` / 主动降载策略）。
enum MemoryPressureLevel {
  moderate,
  runningLow,
  critical,
}

class PhotoWarmupService {
  PhotoWarmupService._();

  static const double _fastFlingEnterPxPerSec = 2200.0;
  static const double _fastFlingExitPxPerSec = 1500.0;
  static const double _idlePxPerSec = 120.0;
  static const int _fastFlingStaleMs = 220;

  static final ValueNotifier<ScrollVelocityTier> _velocityTierNotifier =
      ValueNotifier<ScrollVelocityTier>(ScrollVelocityTier.idle);
  static double _lastVelocityPxPerSec = 0.0;
  static int _lastVelocityUpdateMs = 0;
  static Timer? _fastFlingDecayTimer;

  /// 当前列表滚动速度分档的可监听对象。
  static ValueListenable<ScrollVelocityTier> get scrollVelocityTierListenable =>
      _velocityTierNotifier;

  /// 当前列表滚动速度分档（纯只读计算，不在 getter 中同步修改 Notifier 以避免 build 期副作用）。
  static ScrollVelocityTier get currentScrollVelocityTier {
    final current = _velocityTierNotifier.value;
    if (current == ScrollVelocityTier.fastFling) {
      final elapsed =
          DateTime.now().millisecondsSinceEpoch - _lastVelocityUpdateMs;
      if (elapsed > _fastFlingStaleMs) {
        return ScrollVelocityTier.idle;
      }
    }
    return current;
  }

  static double get lastReportedScrollVelocity => _lastVelocityPxPerSec;

  static void _scheduleFastFlingDecay() {
    _fastFlingDecayTimer?.cancel();
    _fastFlingDecayTimer = Timer(
      const Duration(milliseconds: _fastFlingStaleMs + 8),
      () {
        _fastFlingDecayTimer = null;
        if (_velocityTierNotifier.value != ScrollVelocityTier.fastFling) {
          return;
        }
        final elapsed =
            DateTime.now().millisecondsSinceEpoch - _lastVelocityUpdateMs;
        if (elapsed >= _fastFlingStaleMs) {
          _velocityTierNotifier.value = ScrollVelocityTier.idle;
          PhotoImageProviders.setFastFlingDecodeLimit(false);
        }
      },
    );
  }

  /// 向预热管线汇报实时滚动速度（单位：逻辑像素 / 秒），带迟滞防抖避免边界抖动。
  static void reportScrollVelocity(double pixelsPerSecond) {
    final absVel = pixelsPerSecond.isFinite ? pixelsPerSecond.abs() : 0.0;
    _lastVelocityPxPerSec = absVel;
    _lastVelocityUpdateMs = DateTime.now().millisecondsSinceEpoch;

    final current = _velocityTierNotifier.value;
    final ScrollVelocityTier next;
    if (absVel >= _fastFlingEnterPxPerSec) {
      next = ScrollVelocityTier.fastFling;
    } else if (current == ScrollVelocityTier.fastFling &&
        absVel >= _fastFlingExitPxPerSec) {
      next = ScrollVelocityTier.fastFling;
    } else if (absVel >= _idlePxPerSec) {
      next = ScrollVelocityTier.smooth;
    } else {
      next = ScrollVelocityTier.idle;
    }

    if (next == ScrollVelocityTier.fastFling) {
      _scheduleFastFlingDecay();
    } else {
      _fastFlingDecayTimer?.cancel();
      _fastFlingDecayTimer = null;
    }

    if (next != current) {
      _velocityTierNotifier.value = next;
      PhotoImageProviders.setFastFlingDecodeLimit(
        next == ScrollVelocityTier.fastFling,
      );
    }
  }

  /// 仅供测试重置速度状态。
  static void resetScrollVelocityForTesting() {
    _fastFlingDecayTimer?.cancel();
    _fastFlingDecayTimer = null;
    _lastVelocityPxPerSec = 0.0;
    _lastVelocityUpdateMs = 0;
    _velocityTierNotifier.value = ScrollVelocityTier.idle;
    PhotoImageProviders.setFastFlingDecodeLimit(false);
  }

  /// 等待脱离高速甩滑态；若上下文销毁或任务失效则立即结束。
  static Future<bool> _waitWhileFastFling(
    BuildContext context, {
    bool Function()? isCurrent,
  }) async {
    if (!context.mounted || !(isCurrent?.call() ?? true)) return false;
    if (currentScrollVelocityTier != ScrollVelocityTier.fastFling) {
      return true;
    }
    final completer = Completer<void>();
    void onTierChanged() {
      if (_velocityTierNotifier.value != ScrollVelocityTier.fastFling &&
          !completer.isCompleted) {
        completer.complete();
      }
    }

    _velocityTierNotifier.addListener(onTierChanged);
    try {
      // 最长等待 260ms 安全兜底，防止外部忘记上报 ScrollEndNotification 导致挂起。
      await completer.future.timeout(
        const Duration(milliseconds: 260),
        onTimeout: () {
          if (_velocityTierNotifier.value == ScrollVelocityTier.fastFling) {
            final elapsed =
                DateTime.now().millisecondsSinceEpoch - _lastVelocityUpdateMs;
            if (elapsed >= _fastFlingStaleMs) {
              _velocityTierNotifier.value = ScrollVelocityTier.idle;
            }
          }
        },
      );
    } finally {
      _velocityTierNotifier.removeListener(onTierChanged);
    }
    return context.mounted && (isCurrent?.call() ?? true);
  }

  /// 在列表空闲/低速期批量为本地公开图预生成 120px `scrub` 磁盘缩略图并注册到 [PhotoImageProviders]，
  /// 高速甩滑期间立刻跳过，确保甩滑时直接命中 120px 磁盘小图而非读取原图。
  static Future<int> prebuildScrubMicroThumbs(
    Iterable<PhotoItem> photos, {
    int maxBatch = 8,
    MethodChannel? coupleSyncChannelOverride,
  }) async {
    if (currentScrollVelocityTier == ScrollVelocityTier.fastFling) {
      return 0;
    }
    var built = 0;
    for (final photo in photos) {
      if (built >= maxBatch) break;
      if (currentScrollVelocityTier == ScrollVelocityTier.fastFling) break;
      final sha = photo.sha256?.trim().toLowerCase() ?? '';
      if (sha.isEmpty || !photo.isLocalFile) continue;
      if (PhotoImageProviders.cachedDiskThumbnailPath(
            sha,
            tier: PhotoDecodeTier.scrubMicro,
          ) !=
          null) {
        continue;
      }
      final outPath = await MediaImportService.instance.getOrBuildPyramidThumb(
        sourcePath: photo.assetPath,
        sha256: sha,
        tier: 'scrub',
        coupleSyncChannelOverride: coupleSyncChannelOverride,
      );
      if (outPath != null && outPath.isNotEmpty) {
        built++;
      }
    }
    return built;
  }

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
      case 'ultra':
        cache.maximumSize = 200;
        cache.maximumSizeBytes = 260 << 20;
      case 'high':
        cache.maximumSize = 150;
        cache.maximumSizeBytes = 220 << 20;
      case 'mid':
      default:
        cache.maximumSize = 120;
        cache.maximumSizeBytes = 160 << 20;
    }
  }

  /// V10.0 内存压力分级优雅降载：按严重程度逐步收缩解码缓存并释放非活跃纹理。
  static void handleMemoryPressure([
    MemoryPressureLevel level = MemoryPressureLevel.moderate,
  ]) {
    try {
      final cache = PaintingBinding.instance.imageCache;
      switch (level) {
        case MemoryPressureLevel.moderate:
          cache.clear();
          cache.maximumSize = math.max(64, (cache.maximumSize * 3) ~/ 4);
          cache.maximumSizeBytes = math.max(
            72 << 20,
            (cache.maximumSizeBytes * 3) ~/ 4,
          );
        case MemoryPressureLevel.runningLow:
          cache.clear();
          PhotoImageProviders.clearProviderCache(clearImageCache: false);
          cache.maximumSize = math.max(48, cache.maximumSize ~/ 2);
          cache.maximumSizeBytes = math.max(
            64 << 20,
            cache.maximumSizeBytes ~/ 2,
          );
        case MemoryPressureLevel.critical:
          cache.clear();
          cache.clearLiveImages();
          PhotoImageProviders.clearProviderCache(clearImageCache: true);
          cache.maximumSize = 48;
          cache.maximumSizeBytes = 56 << 20;
      }
    } catch (_) {
      // 纯 Dart 无 Binding 环境下安全忽略。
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
  /// 高速甩滑时自动暂停，减速后瞬间恢复。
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
      if (currentScrollVelocityTier == ScrollVelocityTier.fastFling) {
        final resumed = await _waitWhileFastFling(
          context,
          isCurrent: isCurrent,
        );
        if (!resumed) return;
        if (currentScrollVelocityTier == ScrollVelocityTier.fastFling) {
          return;
        }
      }
      final photo = photos[i];
      if (tier == PhotoDecodeTier.microGrid ||
          tier == PhotoDecodeTier.scrubMicro) {
        final sha = photo.sha256?.trim().toLowerCase() ?? '';
        if (sha.isNotEmpty &&
            photo.isLocalFile &&
            PhotoImageProviders.cachedDiskThumbnailPath(
                  sha,
                  tier: PhotoDecodeTier.scrubMicro,
                ) ==
                null) {
          unawaited(
            MediaImportService.instance.getOrBuildPyramidThumb(
              sourcePath: photo.assetPath,
              sha256: sha,
              tier: 'scrub',
            ),
          );
        }
      }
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
      if (currentScrollVelocityTier == ScrollVelocityTier.fastFling) {
        continue;
      }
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
      if (currentScrollVelocityTier == ScrollVelocityTier.fastFling) {
        final resumed = await _waitWhileFastFling(
          context,
          isCurrent: isCurrent,
        );
        if (!resumed) return;
        if (currentScrollVelocityTier == ScrollVelocityTier.fastFling) {
          return;
        }
      }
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
