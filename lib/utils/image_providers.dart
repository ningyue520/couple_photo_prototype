import 'dart:io';

import 'package:flutter/widgets.dart';

enum PhotoDecodeTier {
  microGrid,
  editorialCard,
  polaroidStage,
  fullHero,
  fullZoomable,
}

class PhotoImageProviders {
  PhotoImageProviders._();

  static const int _maximumProviders = 256;
  static final _cache = <(String, int), ImageProvider>{};

  static ImageProvider<Object> resolveBase(String path) {
    if (path.startsWith('assets/')) {
      return AssetImage(path);
    }
    return FileImage(File(path));
  }

  static ImageProvider _provider(String assetPath, int width) {
    final key = (assetPath, width);
    final existing = _cache.remove(key);
    if (existing != null) {
      _cache[key] = existing;
      return existing;
    }
    final provider = ResizeImage(
      resolveBase(assetPath),
      width: width,
      height: width * 2,
      policy: ResizeImagePolicy.fit,
    );
    if (_cache.length >= _maximumProviders) _cache.remove(_cache.keys.first);
    _cache[key] = provider;
    return provider;
  }

  static void clearProviderCache() => _cache.clear();

  static ImageProvider forTier(
    String assetPath, {
    required PhotoDecodeTier tier,
    required double logicalScreenWidth,
    required double devicePixelRatio,
  }) {
    final width = logicalScreenWidth.isNaN || devicePixelRatio.isNaN
        ? 0.0
        : logicalScreenWidth * devicePixelRatio;
    final safeWidth = width.isNaN ? 0.0 : width;
    final (scale, minimum, maximum) = switch (tier) {
      PhotoDecodeTier.microGrid => (1 / 3, 240.0, 480.0),
      PhotoDecodeTier.editorialCard => (1.0, 480.0, 1080.0),
      PhotoDecodeTier.polaroidStage => (0.5, 520.0, 960.0),
      PhotoDecodeTier.fullHero => (1.0, 720.0, 1440.0),
      PhotoDecodeTier.fullZoomable => (2.2, 1080.0, 2600.0),
    };
    return _provider(
      assetPath,
      (safeWidth * scale).clamp(minimum, maximum).round(),
    );
  }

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
}
