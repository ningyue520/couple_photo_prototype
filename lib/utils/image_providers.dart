import 'package:flutter/widgets.dart';

/// 根据渲染场景计算合适的图片解码宽度，兼顾首帧速度与放大清晰度。
class PhotoImageProviders {
  PhotoImageProviders._();

  static ImageProvider thumbnail(
    String assetPath, {
    required int cacheWidth,
  }) {
    final safeWidth = cacheWidth.clamp(240, 1200);
    return ResizeImage(
      AssetImage(assetPath),
      width: safeWidth,
    );
  }

  static ImageProvider cover(
    String assetPath, {
    required int cacheWidth,
  }) {
    final safeWidth = cacheWidth.clamp(600, 1800);
    return ResizeImage(
      AssetImage(assetPath),
      width: safeWidth,
    );
  }

  static ImageProvider fullScreen(
    String assetPath, {
    required double logicalScreenWidth,
    required double devicePixelRatio,
  }) {
    // 预留 2.2x 双击缩放所需分辨率，同时限制上限避免低端机爆内存
    final targetWidth = (logicalScreenWidth * devicePixelRatio * 2.2)
        .clamp(1080.0, 2600.0)
        .round();
    return ResizeImage(
      AssetImage(assetPath),
      width: targetWidth,
    );
  }
}
