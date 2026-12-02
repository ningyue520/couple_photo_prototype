import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// 从照片像素中提取的自适应配色结果（含感知明暗判断与 Hex 编码）。
class ExtractedPhotoPalette {
  const ExtractedPhotoPalette({
    required this.primaryHex,
    required this.secondaryHex,
    required this.highlightHex,
    required this.isLight,
  });

  final String primaryHex;
  final String secondaryHex;
  final String highlightHex;
  final bool isLight;
}

class _HueBucket {
  double weight = 0;
  double rSum = 0;
  double gSum = 0;
  double bSum = 0;
  double maxSatWeight = 0;
  Color? bestAccent;
}

/// 实时图像取色引擎：对内置 Asset 或用户本地照片快速提取主色、辅色、强调色与自适应明暗。
class PhotoPaletteExtractor {
  PhotoPaletteExtractor._();

  static final Map<String, ExtractedPhotoPalette> _cache =
      <String, ExtractedPhotoPalette>{};

  static const ExtractedPhotoPalette _fallback = ExtractedPhotoPalette(
    primaryHex: '#314454',
    secondaryHex: '#4F3733',
    highlightHex: '#E2B887',
    isLight: false,
  );

  static void clearCache() => _cache.clear();

  static ExtractedPhotoPalette? cachedFor(String path) => _cache[path];

  /// 异步提取指定路径图像的真实流光配色并缓存。
  static Future<ExtractedPhotoPalette> extractFromPath(String path) async {
    final existing = _cache[path];
    if (existing != null) {
      return existing;
    }

    try {
      final Uint8List bytes;
      if (path.startsWith('assets/')) {
        final data = await rootBundle.load(path);
        bytes = data.buffer.asUint8List();
      } else {
        final file = File(path);
        if (!await file.exists()) {
          return _fallback;
        }
        bytes = await file.readAsBytes();
      }

      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 48,
      );
      final frame = await codec.getNextFrame();
      final byteData = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      final width = frame.image.width;
      final height = frame.image.height;
      frame.image.dispose();
      codec.dispose();

      if (byteData == null) {
        return _fallback;
      }
      final result = extractFromRgba(
        byteData.buffer.asUint8List(),
        width: width,
        height: height,
      );
      _cache[path] = result;
      return result;
    } catch (_) {
      return _fallback;
    }
  }

  /// 对原始 RGBA 像素数据执行色相桶聚类与自适应明暗派生（可直接用于单元测试）。
  static ExtractedPhotoPalette extractFromRgba(
    Uint8List rgba, {
    required int width,
    required int height,
  }) {
    final totalPixels = math.min(width * height, rgba.length ~/ 4);
    if (totalPixels <= 0) {
      return _fallback;
    }

    final buckets = List<_HueBucket>.generate(12, (_) => _HueBucket());
    double lumSum = 0.0;
    double rTotal = 0.0;
    double gTotal = 0.0;
    double bTotal = 0.0;
    int validCount = 0;

    for (int i = 0; i < totalPixels; i++) {
      final base = i * 4;
      final a = rgba[base + 3];
      if (a < 128) {
        continue;
      }
      final r = rgba[base] / 255.0;
      final g = rgba[base + 1] / 255.0;
      final b = rgba[base + 2] / 255.0;

      final lum = 0.299 * r + 0.587 * g + 0.114 * b;
      lumSum += lum;
      rTotal += r;
      gTotal += g;
      bTotal += b;
      validCount++;

      final color = Color.from(alpha: 1.0, red: r, green: g, blue: b);
      final hsl = HSLColor.fromColor(color);
      // 跳过接近纯黑/纯白的无效噪声像素入色相桶，但中低饱和彩度仍保留
      if (hsl.saturation < 0.08 && (hsl.lightness < 0.12 || hsl.lightness > 0.92)) {
        continue;
      }

      final y = (i ~/ math.max(1, width)) / math.max(1, height);
      final centerBias = y > 0.15 && y < 0.85 ? 1.25 : 0.85;
      final satWeight = (0.25 + hsl.saturation * 1.8) * centerBias;
      final bucketIdx = ((hsl.hue / 30.0).floor()) % 12;
      final bucket = buckets[bucketIdx];
      bucket.weight += satWeight;
      bucket.rSum += r * satWeight;
      bucket.gSum += g * satWeight;
      bucket.bSum += b * satWeight;

      final vividScore = hsl.saturation * (1.0 - (hsl.lightness - 0.55).abs());
      if (vividScore > bucket.maxSatWeight) {
        bucket.maxSatWeight = vividScore;
        bucket.bestAccent = color;
      }
    }

    if (validCount == 0) {
      return _fallback;
    }

    final meanLum = (lumSum / validCount).clamp(0.0, 1.0);
    final bool isLight = meanLum >= 0.46;

    final avgColor = Color.from(
      alpha: 1.0,
      red: (rTotal / validCount).clamp(0.0, 1.0),
      green: (gTotal / validCount).clamp(0.0, 1.0),
      blue: (bTotal / validCount).clamp(0.0, 1.0),
    );

    final indexed = <_HueBucket>[
      for (final b in buckets)
        if (b.weight > 0) b,
    ]..sort((a, b) => b.weight.compareTo(a.weight));

    Color rawPrimary = avgColor;
    Color rawSecondary = avgColor;
    Color rawAccent = avgColor;

    if (indexed.isNotEmpty) {
      final first = indexed.first;
      rawPrimary = Color.from(
        alpha: 1.0,
        red: (first.rSum / first.weight).clamp(0.0, 1.0),
        green: (first.gSum / first.weight).clamp(0.0, 1.0),
        blue: (first.bSum / first.weight).clamp(0.0, 1.0),
      );
      rawAccent = first.bestAccent ?? rawPrimary;

      final pHue = HSLColor.fromColor(rawPrimary).hue;
      _HueBucket? secondPick;
      for (final candidate in indexed.skip(1)) {
        final candColor = Color.from(
          alpha: 1.0,
          red: (candidate.rSum / candidate.weight).clamp(0.0, 1.0),
          green: (candidate.gSum / candidate.weight).clamp(0.0, 1.0),
          blue: (candidate.bSum / candidate.weight).clamp(0.0, 1.0),
        );
        final diff = _hueDistance(pHue, HSLColor.fromColor(candColor).hue);
        if (diff >= 38.0) {
          secondPick = candidate;
          break;
        }
      }
      if (secondPick != null) {
        rawSecondary = Color.from(
          alpha: 1.0,
          red: (secondPick.rSum / secondPick.weight).clamp(0.0, 1.0),
          green: (secondPick.gSum / secondPick.weight).clamp(0.0, 1.0),
          blue: (secondPick.bSum / secondPick.weight).clamp(0.0, 1.0),
        );
        if (secondPick.maxSatWeight > first.maxSatWeight * 1.1 &&
            secondPick.bestAccent != null) {
          rawAccent = secondPick.bestAccent!;
        }
      } else {
        final hsl = HSLColor.fromColor(rawPrimary);
        rawSecondary = hsl.withHue((hsl.hue + 34.0) % 360.0).toColor();
      }
    } else {
      final hsl = HSLColor.fromColor(avgColor);
      rawSecondary = hsl.withHue((hsl.hue + 28.0) % 360.0).toColor();
    }

    final Color tunedPrimary = _tuneSurfaceColor(rawPrimary, isLight: isLight, offset: 0.0);
    final Color tunedSecondary = _tuneSurfaceColor(
      rawSecondary,
      isLight: isLight,
      offset: isLight ? -0.05 : 0.04,
    );
    final Color tunedHighlight = _tuneAccentColor(rawAccent, isLight: isLight);

    return ExtractedPhotoPalette(
      primaryHex: _toHex(tunedPrimary),
      secondaryHex: _toHex(tunedSecondary),
      highlightHex: _toHex(tunedHighlight),
      isLight: isLight,
    );
  }

  static double _hueDistance(double a, double b) {
    final diff = (a - b).abs();
    return diff > 180.0 ? 360.0 - diff : diff;
  }

  static Color _tuneSurfaceColor(
    Color color, {
    required bool isLight,
    required double offset,
  }) {
    final hsl = HSLColor.fromColor(color);
    if (isLight) {
      // 清透浅雾光感背景：高明度 + 优雅低中饱和度，保证深墨文字清晰锐利
      final s = hsl.saturation.clamp(0.18, 0.46);
      final l = (hsl.lightness + 0.14 + offset).clamp(0.80, 0.92);
      return hsl.withSaturation(s).withLightness(l).toColor();
    }
    // 浓郁流光暗房背景：解禁暗灰上限，展现饱满情绪色彩同时保证雾白字对比度
    final s = hsl.saturation.clamp(0.28, 0.66);
    final l = (hsl.lightness + offset).clamp(0.20, 0.40);
    return hsl.withSaturation(s).withLightness(l).toColor();
  }

  static Color _tuneAccentColor(Color color, {required bool isLight}) {
    final hsl = HSLColor.fromColor(color);
    if (isLight) {
      // 浅底上的点缀强调色：深邃饱和清晰
      return hsl
          .withSaturation(hsl.saturation.clamp(0.45, 0.82))
          .withLightness(hsl.lightness.clamp(0.32, 0.46))
          .toColor();
    }
    // 暗底上的点缀强调色：明亮柔和有光感
    return hsl
        .withSaturation(hsl.saturation.clamp(0.42, 0.85))
        .withLightness(hsl.lightness.clamp(0.60, 0.76))
        .toColor();
  }

  static String _toHex(Color color) {
    final r = (color.r * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    final g = (color.g * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    final b = (color.b * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
    return '#${(r + g + b).toUpperCase()}';
  }
}
