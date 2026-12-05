import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';

/// 从照片像素中提取的自适应配色结果（含感知明暗判断、Hex 编码与取色算法版本号）。
class ExtractedPhotoPalette {
  const ExtractedPhotoPalette({
    required this.primaryHex,
    required this.secondaryHex,
    required this.highlightHex,
    required this.isLight,
    this.isFallback = false,
    this.paletteVersion = PhotoItem.currentPaletteVersion,
  });

  final String primaryHex;
  final String secondaryHex;
  final String highlightHex;
  final bool isLight;
  final bool isFallback;
  final int paletteVersion;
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

  static const int _maximumCacheEntries = 256;
  static const int maxConcurrentExtractions = 2;
  static final Map<String, Future<ExtractedPhotoPalette>> _inFlight = {};
  static int _activeExtractions = 0;
  static bool _paused = false;
  static final List<Completer<void>> _waitQueue = <Completer<void>>[];

  static const ExtractedPhotoPalette _fallback = ExtractedPhotoPalette(
    primaryHex: '#1F1C19',
    secondaryHex: '#26201E',
    highlightHex: '#DDA8B3',
    isLight: false,
    isFallback: true,
    paletteVersion: 1,
  );

  static bool get isPaused => _paused;
  static int get activeExtractionCount => _activeExtractions;

  /// 在排他存储冻结或高优交互期间暂停新的后台取色解码，恢复后自动继续放行队列。
  static void setPaused(bool paused) {
    if (_paused == paused) return;
    _paused = paused;
    if (!paused) {
      _drainWaitQueue();
    }
  }

  static void _drainWaitQueue() {
    while (!_paused &&
        _activeExtractions < maxConcurrentExtractions &&
        _waitQueue.isNotEmpty) {
      final next = _waitQueue.removeAt(0);
      if (!next.isCompleted) {
        _activeExtractions++;
        next.complete();
      }
    }
  }

  static Future<void> _acquireSlot() async {
    if (!_paused && _activeExtractions < maxConcurrentExtractions) {
      _activeExtractions++;
      return;
    }
    final completer = Completer<void>();
    _waitQueue.add(completer);
    await completer.future;
  }

  static void _releaseSlot() {
    if (_activeExtractions > 0) {
      _activeExtractions--;
    }
    _drainWaitQueue();
  }

  static void clearCache() => _cache.clear();

  static ExtractedPhotoPalette? cachedFor(String path) => _cache[path];

  /// Extracts a palette once per path while concurrent callers wait.
  /// Enforces a cross-path concurrency cap of [maxConcurrentExtractions].
  static Future<ExtractedPhotoPalette> extractFromPath(String path) {
    final cached = _cache.remove(path);
    if (cached != null) {
      _cache[path] = cached;
      return Future.value(cached);
    }
    final pending = _inFlight[path];
    if (pending != null) return pending;
    final future = _extractQueued(path).whenComplete(() {
      _inFlight.remove(path);
    });
    _inFlight[path] = future;
    return future;
  }

  static Future<ExtractedPhotoPalette> _extractQueued(String path) async {
    await _acquireSlot();
    try {
      return await _extract(path);
    } finally {
      _releaseSlot();
    }
  }

  static Future<ExtractedPhotoPalette> _extract(String path) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      if (path.startsWith('assets/')) {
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
      } else {
        final file = File(path);
        if (!await file.exists()) return _fallback;
        buffer = await ui.ImmutableBuffer.fromFilePath(path);
      }
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final scale = math.min(
        1.0,
        48 / math.max(descriptor.width, descriptor.height),
      );
      codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * scale).round()),
        targetHeight: math.max(1, (descriptor.height * scale).round()),
      );
      image = (await codec.getNextFrame()).image;
      final byteData = await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (byteData == null) return _fallback;
      final result = extractFromRgba(
        byteData.buffer.asUint8List(
          byteData.offsetInBytes,
          byteData.lengthInBytes,
        ),
        width: image.width,
        height: image.height,
      );
      if (result.isFallback) return result;
      if (_cache.length >= _maximumCacheEntries) {
        _cache.remove(_cache.keys.first);
      }
      _cache[path] = result;
      return result;
    } catch (_) {
      return _fallback;
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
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
      if (hsl.saturation < 0.08 &&
          (hsl.lightness < 0.12 || hsl.lightness > 0.92)) {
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

    final Color tunedPrimary = tuneSurfaceColor(
      rawPrimary,
      isLight: isLight,
      offset: 0.0,
    );
    final Color tunedSecondary = tuneSurfaceColor(
      rawSecondary,
      isLight: isLight,
      offset: isLight ? -0.02 : 0.03,
    );
    final Color tunedHighlight = tuneAccentColor(rawAccent, isLight: isLight);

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

  /// 暖纸画廊 & 暖炭暗房极轻随图微染（3%–8% 彩度），衬托照片原色不抢戏。
  static Color tuneSurfaceColor(
    Color color, {
    required bool isLight,
    double offset = 0.0,
  }) {
    final hsl = HSLColor.fromColor(color);
    final bool isYellowBand = hsl.hue >= 28.0 && hsl.hue < 82.0;
    if (isLight) {
      // 浅色态：极低彩度后混入 68% 暖纸基底 #FAF7F2，呈现细腻相纸微染
      final s = isYellowBand
          ? hsl.saturation.clamp(0.03, 0.07)
          : hsl.saturation.clamp(0.04, 0.11);
      final l = (0.94 + (hsl.lightness - 0.5) * 0.04 + offset).clamp(0.93, 0.97);
      final soft = hsl.withSaturation(s).withLightness(l).toColor();
      return Color.lerp(soft, const Color(0xFFFAF7F2), 0.68)!;
    }
    // 深色态：低饱和暖炭暗房，混入 55% 中性暖黑 #121110 避免发闷发浊
    final s = isYellowBand
        ? hsl.saturation.clamp(0.06, 0.13)
        : hsl.saturation.clamp(0.08, 0.20);
    final l = (hsl.lightness * 0.28 + 0.10 + offset).clamp(0.11, 0.19);
    final dark = hsl.withSaturation(s).withLightness(l).toColor();
    return Color.lerp(dark, const Color(0xFF121110), 0.55)!;
  }

  /// 避开脏黄、暗泥黄与脏绿区间的防脏色相映射。
  static double refineAccentHue(double hue, double saturation) {
    if (hue >= 34.0 && hue < 52.0) {
      // 暖橙黄 -> 烟粉玫瑰
      final t = (hue - 34.0) / 18.0;
      return 344.0 + t * 12.0;
    }
    if (hue >= 52.0 && hue < 76.0) {
      // 明黄/土黄 -> 复古暖陶 / 玫瑰金（色相 < 34.0）
      final t = (hue - 52.0) / 24.0;
      return 18.0 + t * 10.0;
    }
    if (hue >= 76.0 && hue < 118.0) {
      // 黄绿/泥绿 -> 克制鼠尾草绿
      final t = (hue - 76.0) / 42.0;
      return 134.0 + t * 18.0;
    }
    return hue;
  }

  /// 高定防脏强调色提纯：低饱和灰回落干枯玫瑰，整体收敛彩度保持高级感。
  static Color tuneAccentColor(Color color, {required bool isLight}) {
    final hsl = HSLColor.fromColor(color);
    if (hsl.saturation < 0.14) {
      return isLight ? const Color(0xFFB56576) : const Color(0xFFDDA8B3);
    }
    final safeHue = refineAccentHue(hsl.hue, hsl.saturation);
    final bool isGreenBand = safeHue >= 118.0 && safeHue <= 170.0;
    final bool isRedPurpleBand = safeHue >= 265.0 || safeHue < 20.0;
    if (isLight) {
      final double maxSat = isRedPurpleBand
          ? 0.34
          : (isGreenBand ? 0.34 : 0.44);
      final double minSat = isRedPurpleBand
          ? 0.18
          : (isGreenBand ? 0.20 : 0.24);
      return hsl
          .withHue(safeHue)
          .withSaturation(hsl.saturation.clamp(minSat, maxSat))
          .withLightness(hsl.lightness.clamp(0.42, 0.54))
          .toColor();
    }
    final double maxSat = isRedPurpleBand
        ? 0.36
        : (isGreenBand ? 0.38 : 0.48);
    return hsl
        .withHue(safeHue)
        .withSaturation(hsl.saturation.clamp(0.24, maxSat))
        .withLightness(hsl.lightness.clamp(0.68, 0.78))
        .toColor();
  }

  static String _toHex(Color color) {
    final r = (color.r * 255)
        .round()
        .clamp(0, 255)
        .toRadixString(16)
        .padLeft(2, '0');
    final g = (color.g * 255)
        .round()
        .clamp(0, 255)
        .toRadixString(16)
        .padLeft(2, '0');
    final b = (color.b * 255)
        .round()
        .clamp(0, 255)
        .toRadixString(16)
        .padLeft(2, '0');
    return '#${(r + g + b).toUpperCase()}';
  }
}
