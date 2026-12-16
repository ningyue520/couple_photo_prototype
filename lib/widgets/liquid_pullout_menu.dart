import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/haptics_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'optical_surface_card.dart';

/// 液态轻菜单覆盖底层画面的光学采样指标（支持局部区域像素采样与首帧元数据兜底）。
@immutable
class LiquidGlassBackdropMetrics {
  const LiquidGlassBackdropMetrics({
    required this.luminance,
    this.contrastStdDev = 0.0,
    this.tintColor,
    this.isSampled = false,
  });

  /// 底层区域平均感知亮度（0.0 纯黑 ~ 1.0 纯白）。
  final double luminance;

  /// 底层区域亮度标准差（0.0 纯色 ~ 0.5 高对比复杂纹理/明暗交界线）。
  final double contrastStdDev;

  /// 底层照片的轻度环境色（用于极克制地染润磨砂玻璃基底）。
  final Color? tintColor;

  /// 是否来源于真实局部像素采样。
  final bool isSampled;

  /// 将两个底层指标（例如照片边缘与画布背景）按权重柔和混合。
  LiquidGlassBackdropMetrics blendWith(
    LiquidGlassBackdropMetrics other,
    double otherWeight,
  ) {
    final double w = otherWeight.clamp(0.0, 1.0);
    final double baseW = 1.0 - w;
    final double avgLum = (luminance * baseW + other.luminance * w).clamp(
      0.0,
      1.0,
    );
    // 两块区域本身的亮度差异也会提升跨越边界时的视觉对比复杂度。
    final double crossEdgeSpread = (luminance - other.luminance).abs() *
        math.sqrt(w * baseW);
    final double combinedStd = math
        .sqrt(
          contrastStdDev * contrastStdDev * baseW +
              other.contrastStdDev * other.contrastStdDev * w +
              crossEdgeSpread * crossEdgeSpread,
        )
        .clamp(0.0, 0.5);
    return LiquidGlassBackdropMetrics(
      luminance: avgLum,
      contrastStdDev: combinedStd,
      tintColor: tintColor != null && other.tintColor != null
          ? Color.lerp(tintColor, other.tintColor, w)
          : (tintColor ?? other.tintColor),
      isSampled: isSampled || other.isSampled,
    );
  }

  /// 基于原始 RGBA 像素数据，在归一化区域 [region] 内计算平均感知亮度与纹理复杂度标准差。
  static LiquidGlassBackdropMetrics fromRgba(
    Uint8List rgba, {
    required int width,
    required int height,
    Rect region = const Rect.fromLTWH(0.32, 0.08, 0.66, 0.58),
  }) {
    if (width <= 0 || height <= 0 || rgba.length < width * height * 4) {
      return const LiquidGlassBackdropMetrics(
        luminance: 0.42,
        contrastStdDev: 0.16,
      );
    }
    final int x0 = (region.left.clamp(0.0, 0.95) * width).floor().clamp(
      0,
      width - 1,
    );
    final int y0 = (region.top.clamp(0.0, 0.95) * height).floor().clamp(
      0,
      height - 1,
    );
    final int x1 = (region.right.clamp(0.05, 1.0) * width).ceil().clamp(
      x0 + 1,
      width,
    );
    final int y1 = (region.bottom.clamp(0.05, 1.0) * height).ceil().clamp(
      y0 + 1,
      height,
    );

    double lumSum = 0.0;
    double lumSqSum = 0.0;
    double rSum = 0.0;
    double gSum = 0.0;
    double bSum = 0.0;
    int count = 0;

    for (int y = y0; y < y1; y++) {
      final int rowOffset = y * width * 4;
      for (int x = x0; x < x1; x++) {
        final int idx = rowOffset + x * 4;
        final int a = rgba[idx + 3];
        if (a < 16) continue;
        final double r = rgba[idx] / 255.0;
        final double g = rgba[idx + 1] / 255.0;
        final double b = rgba[idx + 2] / 255.0;
        // 采用 Rec.709 感知亮度，贴合人眼对绿草/天空/暗影的明暗直觉。
        final double luma = 0.2126 * r + 0.7152 * g + 0.0722 * b;
        lumSum += luma;
        lumSqSum += luma * luma;
        rSum += r;
        gSum += g;
        bSum += b;
        count++;
      }
    }

    if (count == 0) {
      return const LiquidGlassBackdropMetrics(
        luminance: 0.42,
        contrastStdDev: 0.16,
      );
    }

    final double mean = (lumSum / count).clamp(0.0, 1.0);
    final double variance = math.max(0.0, (lumSqSum / count) - mean * mean);
    final double stdDev = math.sqrt(variance).clamp(0.0, 0.5);
    final Color avgTint = Color.fromARGB(
      255,
      ((rSum / count) * 255.0).round().clamp(0, 255),
      ((gSum / count) * 255.0).round().clamp(0, 255),
      ((bSum / count) * 255.0).round().clamp(0, 255),
    );

    return LiquidGlassBackdropMetrics(
      luminance: mean,
      contrastStdDev: stdDev,
      tintColor: avgTint,
      isSampled: true,
    );
  }
}

/// 照片自适应液态毛玻璃解析后的完整视觉样式快照（纯值对象，便于 WCAG 对比度单测验证）。
@immutable
class AdaptiveLiquidGlassStyle {
  const AdaptiveLiquidGlassStyle({
    required this.useDarkGlass,
    required this.surfaceBaseColor,
    required this.surfaceTopColor,
    required this.surfaceBottomColor,
    required this.scrollFadeColor,
    required this.borderColor,
    required this.topSpecularColor,
    required this.dividerColor,
    required this.textPrimary,
    required this.textSecondary,
    required this.iconColor,
    required this.accentColor,
    required this.dangerColor,
    required this.badgeFillColor,
    required this.badgeTextColor,
    required this.splashColor,
    required this.destructiveSplashColor,
    required this.blurSigma,
    required this.barrierColor,
  });

  /// 当前自适应结果是否为深色烟熏磨砂玻璃（false 为柔雾乳白毛玻璃）。
  final bool useDarkGlass;
  final Color surfaceBaseColor;
  final Color surfaceTopColor;
  final Color surfaceBottomColor;
  final Color scrollFadeColor;
  final Color borderColor;
  final Color topSpecularColor;
  final Color dividerColor;
  final Color textPrimary;
  final Color textSecondary;
  final Color iconColor;
  final Color accentColor;
  final Color dangerColor;
  final Color badgeFillColor;
  final Color badgeTextColor;
  final Color splashColor;
  final Color destructiveSplashColor;
  final double blurSigma;
  final Color barrierColor;
}

/// 轻量级局部照片采样缓存（LRU 上限 64 条，单张缩放至 <=48px 解码，零主线程卡顿）。
class LiquidGlassBackdropSampler {
  LiquidGlassBackdropSampler._();

  static final Map<String, LiquidGlassBackdropMetrics> _cache =
      <String, LiquidGlassBackdropMetrics>{};
  static const int _maxCacheEntries = 64;

  static void clearCache() => _cache.clear();

  static String _cacheKey(String path, Rect region) {
    return '$path|'
        '${(region.left * 100).round()},'
        '${(region.top * 100).round()},'
        '${(region.right * 100).round()},'
        '${(region.bottom * 100).round()}';
  }

  static LiquidGlassBackdropMetrics? cachedFor(
    String path, {
    Rect region = const Rect.fromLTWH(0.32, 0.08, 0.66, 0.58),
  }) {
    final String key = _cacheKey(path, region);
    final LiquidGlassBackdropMetrics? hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit;
    }
    return hit;
  }

  /// 异步采样照片菜单覆盖区域的平均亮度与纹理方差；失败返回 null 以无缝沿用首帧兜底。
  static Future<LiquidGlassBackdropMetrics?> sampleFromPath(
    String path, {
    Rect region = const Rect.fromLTWH(0.32, 0.08, 0.66, 0.58),
  }) async {
    if (path.trim().isEmpty) return null;
    final LiquidGlassBackdropMetrics? cached = cachedFor(path, region: region);
    if (cached != null) return cached;

    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      if (path.startsWith('assets/')) {
        try {
          buffer = await ui.ImmutableBuffer.fromAsset(path);
        } catch (_) {
          final ByteData data = await rootBundle.load(path);
          buffer = await ui.ImmutableBuffer.fromUint8List(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          );
        }
      } else {
        final File file = File(path);
        if (!await file.exists()) return null;
        buffer = await ui.ImmutableBuffer.fromFilePath(path);
      }
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final int maxDim = math.max(descriptor.width, descriptor.height);
      if (maxDim <= 0) return null;
      // 跳过 1x1 占位极小测试像素图，避免覆写上层传入的语义兜底亮度。
      if (descriptor.width <= 2 && descriptor.height <= 2) {
        return null;
      }
      final double scale = math.min(1.0, 48.0 / maxDim);
      codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * scale).round()),
        targetHeight: math.max(1, (descriptor.height * scale).round()),
      );
      image = (await codec.getNextFrame()).image;
      final ByteData? byteData = await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (byteData == null) return null;
      final LiquidGlassBackdropMetrics metrics =
          LiquidGlassBackdropMetrics.fromRgba(
            byteData.buffer.asUint8List(
              byteData.offsetInBytes,
              byteData.lengthInBytes,
            ),
            width: image.width,
            height: image.height,
            region: region,
          );
      final String key = _cacheKey(path, region);
      if (_cache.length >= _maxCacheEntries) {
        _cache.remove(_cache.keys.first);
      }
      _cache[key] = metrics;
      return metrics;
    } catch (_) {
      return null;
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }
}

/// 根据当前主题与菜单覆盖区域的照片光学指标，解析自适应毛玻璃样式：
/// - 保留真实半透毛玻璃呼吸感（稳态动态高斯模糊 `sigma 16~24` + 顶部受光折射高光）；
/// - 浅色主题遇暗调/深阴影复杂照片（`luminance < 0.50`）自动切换为「烟熏深色毛玻璃 + 高对比象牙白字」，
///   亮调照片保持「柔雾乳白毛玻璃 + 深暖炭字」；
/// - 遇到高频杂乱纹理或明暗交界线（`contrastStdDev` 偏高）时自动加大磨砂模糊与雾度浓度，
///   确保极端最坏背衬下文字与破坏性红字均满足 WCAG AA+ 可读性。
AdaptiveLiquidGlassStyle resolveAdaptiveLiquidGlassStyle({
  required AdaptivePhotoTheme theme,
  LiquidGlassBackdropMetrics? backdrop,
  bool blurActive = true,
}) {
  final double lum = (backdrop?.luminance ?? (theme.isLight ? 0.72 : 0.24))
      .clamp(0.0, 1.0);
  final double stdDev = (backdrop?.contrastStdDev ?? 0.08).clamp(0.0, 0.5);

  // 深色主题始终保持深色烟熏磨砂气质；
  // 浅色主题根据菜单背后照片实际明暗自适应翻转（暗图/复杂阴影图切换烟熏深玻璃，亮图维持乳白柔雾玻璃）。
  final bool useDarkGlass = !theme.isLight || (backdrop != null && lum < 0.50);

  // 纹理越杂乱（如树叶+天空+草地、深浅分界线），雾度与模糊半径平滑增强以“压平杂纹、保住字锐度”。
  final double complexityBoost = ((stdDev - 0.10) * 0.45).clamp(0.0, 0.10);
  // 若跨越反向明暗照片（例如深玻璃压在纯亮天空上，或浅玻璃压在深暗阴影边上），额外小幅加浓防透底。
  final double crossToneBoost = useDarkGlass
      ? ((lum - 0.45) * 0.18).clamp(0.0, 0.08)
      : ((0.62 - lum) * 0.22).clamp(0.0, 0.08);

  // 开启实时模糊时保持通透毛玻璃观感（0.74~0.86）；动画期或关闭模糊时适度增厚（0.88~0.94）避免杂纹刺穿。
  final double baseAlpha = blurActive
      ? (useDarkGlass ? 0.75 : 0.78)
      : (useDarkGlass ? 0.89 : 0.91);
  final double effectiveAlpha = (baseAlpha + complexityBoost + crossToneBoost)
      .clamp(0.72, blurActive ? 0.88 : 0.95);

  final double blurSigma = (16.5 + stdDev * 26.0).clamp(16.0, 24.0);

  final Color rawBase = useDarkGlass
      ? (theme.isLight ? const Color(0xFF1A191C) : theme.glassFillElevated)
      : theme.paperFrameBg;
  final Color opaqueBase = rawBase.withValues(alpha: 1.0);

  // 极克制地吸收 8% 照片环境色，让毛玻璃如同从当前画面光影中凝结而出，同时绝不浑浊。
  final Color? photoTint = backdrop?.tintColor;
  final Color harmonizedBase = photoTint != null
      ? Color.lerp(
          opaqueBase,
          useDarkGlass
              ? Color.lerp(photoTint, const Color(0xFF141316), 0.72)!
              : Color.lerp(photoTint, const Color(0xFFFAF8F4), 0.78)!,
          0.35,
        )!
      : opaqueBase;

  final Color surfaceBaseColor = harmonizedBase.withValues(
    alpha: effectiveAlpha,
  );
  // 将顶部微妙受光折射高光与底色通过 Color.alphaBlend 真实合成到渐变中，
  // 彻底杜绝 BoxDecoration 同时设 color 与 gradient 吞掉底色的 Flutter 渲染坑。
  final Color topHighlightOverlay = useDarkGlass
      ? Colors.white.withValues(alpha: 0.09)
      : Colors.white.withValues(alpha: 0.34);
  final Color bottomShadeOverlay = useDarkGlass
      ? Colors.black.withValues(alpha: 0.10)
      : theme.surfaceSecondary.withValues(alpha: 0.14);

  final Color surfaceTopColor = Color.alphaBlend(
    topHighlightOverlay,
    surfaceBaseColor,
  );
  final Color surfaceBottomColor = Color.alphaBlend(
    bottomShadeOverlay,
    surfaceBaseColor,
  );

  final Color textPrimary = useDarkGlass
      ? const Color(0xFFFAF7F2)
      : const Color(0xFF1A1715);
  final Color textSecondary = useDarkGlass
      ? const Color(0xFFD6D0C8)
      : const Color(0xFF56504A);
  final Color iconColor = textPrimary.withValues(alpha: 0.90);

  // 强调色与破坏性红字按深/浅毛玻璃双态校准，保证在烟熏深玻璃上依然明快清晰、绝不发暗隐身。
  final Color accentColor = useDarkGlass
      ? (theme.accent.computeLuminance() < 0.28
            ? Color.lerp(theme.accent, const Color(0xFFFFD8A8), 0.45)!
            : theme.accent)
      : (theme.accent.computeLuminance() > 0.45
            ? Color.lerp(theme.accent, const Color(0xFF3A2A1E), 0.35)!
            : theme.accent);
  final Color dangerColor = useDarkGlass
      ? const Color(0xFFFF8F8A)
      : const Color(0xFFBA2626);

  final Color borderColor = useDarkGlass
      ? Colors.white.withValues(alpha: 0.20)
      : Colors.white.withValues(alpha: 0.72);
  final Color topSpecularColor = useDarkGlass
      ? Colors.white.withValues(alpha: 0.28)
      : Colors.white.withValues(alpha: 0.85);
  final Color dividerColor = useDarkGlass
      ? Colors.white.withValues(alpha: 0.14)
      : const Color(0xFF1A1715).withValues(alpha: 0.10);

  final Color badgeFillColor = useDarkGlass
      ? Colors.white.withValues(alpha: 0.13)
      : const Color(0xFF1A1715).withValues(alpha: 0.07);
  final Color badgeTextColor = textSecondary;

  final Color splashColor = accentColor.withValues(
    alpha: useDarkGlass ? 0.18 : 0.11,
  );
  final Color destructiveSplashColor = dangerColor.withValues(
    alpha: useDarkGlass ? 0.18 : 0.10,
  );

  final Color barrierColor = theme.pack.opticalShadowInk.withValues(
    alpha: useDarkGlass ? 0.24 : 0.14,
  );

  return AdaptiveLiquidGlassStyle(
    useDarkGlass: useDarkGlass,
    surfaceBaseColor: surfaceBaseColor,
    surfaceTopColor: surfaceTopColor,
    surfaceBottomColor: surfaceBottomColor,
    scrollFadeColor: harmonizedBase,
    borderColor: borderColor,
    topSpecularColor: topSpecularColor,
    dividerColor: dividerColor,
    textPrimary: textPrimary,
    textSecondary: textSecondary,
    iconColor: iconColor,
    accentColor: accentColor,
    dangerColor: dangerColor,
    badgeFillColor: badgeFillColor,
    badgeTextColor: badgeTextColor,
    splashColor: splashColor,
    destructiveSplashColor: destructiveSplashColor,
    blurSigma: blurSigma,
    barrierColor: barrierColor,
  );
}

/// 液态吸附轻菜单中的单个动作项。
@immutable
class LiquidPulloutMenuAction {
  const LiquidPulloutMenuAction({
    this.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.isDestructive = false,
    this.isPrimary = false,
    this.accentTint = false,
    this.trailingBadge,
    this.semanticLabel,
    this.inlineActions = const [],
  });

  final Key? key;
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool isDestructive;

  /// 是否归入顶部高频主区（顶部优先展示最高频 4 项，其余由 0.6px 细分隔线收纳于下方）。
  final bool isPrimary;

  /// 是否使用主题强调色点亮图标（例如协同/高亮状态）。
  final bool accentTint;

  /// 可选极简等宽尾标（使用 `WithYouMono` 展示）。
  final String? trailingBadge;

  /// 可选无障碍朗读标签（默认回落 [label]）。
  final String? semanticLabel;

  /// Compact actions displayed beside this row.
  final List<LiquidPulloutMenuAction> inlineActions;
}

/// 液态吸附轻菜单几何排布快照（纯数据结构，便于跨端与窄屏回归单测确定性校验）。
@immutable
class LiquidPulloutMenuGeometry {
  const LiquidPulloutMenuGeometry({
    required this.anchorRect,
    required this.cardLeft,
    required this.cardTop,
    required this.cardWidth,
    required this.maxCardHeight,
    required this.bridgeGap,
    required this.opensAbove,
    required this.screenSize,
  });

  final Rect anchorRect;
  final double cardLeft;
  final double cardTop;
  final double cardWidth;
  final double maxCardHeight;
  final double bridgeGap;
  final bool opensAbove;
  final Size screenSize;

  double get cardRight => cardLeft + cardWidth;

  /// 锚点圆钮中心。
  Offset get knobCenter => anchorRect.center;

  /// 锚点圆钮半径（默认 18dp，对应 36×36 顶栏圆钮）。
  double get knobRadius =>
      (math.min(anchorRect.width, anchorRect.height) * 0.5).clamp(16.0, 22.0);
}

/// 纯函数计算液态吸附轻菜单在手机竖/横屏、极窄屏、平板竖/横屏（含对开明信片态）下的精确锚定几何。
LiquidPulloutMenuGeometry computeLiquidPulloutMenuGeometry({
  required Size screenSize,
  required EdgeInsets safePadding,
  Rect? anchorRect,
  double bridgeGap = 10.0,
}) {
  final double screenW =
      screenSize.width.isFinite && screenSize.width > 0 ? screenSize.width : 390.0;
  final double screenH =
      screenSize.height.isFinite && screenSize.height > 0 ? screenSize.height : 844.0;
  final Size safeScreen = Size(screenW, screenH);

  final double padLeft = safePadding.left.isFinite && safePadding.left > 0
      ? safePadding.left
      : 0.0;
  final double padRight = safePadding.right.isFinite && safePadding.right > 0
      ? safePadding.right
      : 0.0;
  final double padTop = safePadding.top.isFinite && safePadding.top > 0
      ? safePadding.top
      : 0.0;
  final double padBottom = safePadding.bottom.isFinite && safePadding.bottom > 0
      ? safePadding.bottom
      : 0.0;

  const double defaultKnobSize = 36.0;
  const double edgeMargin = 12.0;

  final Rect rawAnchor =
      (anchorRect != null &&
          anchorRect.width.isFinite &&
          anchorRect.height.isFinite &&
          anchorRect.left.isFinite &&
          anchorRect.top.isFinite &&
          anchorRect.width > 4.0 &&
          anchorRect.height > 4.0)
      ? anchorRect
      : Rect.fromLTWH(
          math.max(
            padLeft + edgeMargin,
            screenW - padRight - 14.0 - defaultKnobSize,
          ),
          padTop + 9.0,
          defaultKnobSize,
          defaultKnobSize,
        );

  final double clampedKnobW = rawAnchor.width.clamp(32.0, 44.0);
  final double clampedKnobH = rawAnchor.height.clamp(32.0, 44.0);
  final double maxAnchorLeft = math.max(
    padLeft + 6.0,
    screenW - padRight - 6.0 - clampedKnobW,
  );
  final double maxAnchorTop = math.max(
    padTop + 4.0,
    screenH - padBottom - 6.0 - clampedKnobH,
  );
  final Rect safeAnchor = Rect.fromLTWH(
    rawAnchor.left.clamp(padLeft + 6.0, maxAnchorLeft),
    rawAnchor.top.clamp(padTop + 4.0, maxAnchorTop),
    clampedKnobW,
    clampedKnobH,
  );

  // 浮卡宽度 210~248dp，窄屏严格自适应 min(232, screenWidth - 32)，避免遮挡中央主体。
  final double safeHorizontalSpan = math.max(
    180.0,
    screenW - padLeft - padRight - edgeMargin * 2,
  );
  final double targetWidth;
  if (screenW < 360.0) {
    targetWidth = math.min(232.0, screenW - 32.0);
  } else if (screenW >= 600.0) {
    targetWidth = 244.0;
  } else {
    targetWidth = 232.0;
  }
  final double minWidthBound = math.min(210.0, safeHorizontalSpan);
  final double maxWidthBound = math.min(248.0, safeHorizontalSpan);
  final double cardWidth = targetWidth.clamp(minWidthBound, maxWidthBound);

  // 水平优先与触发圆钮右缘对齐：在平板横屏对开态下天然停留在左侧照片区右上角，绝不越界侵入右侧明信片侧板。
  final double minCardLeft = padLeft + edgeMargin;
  final double maxCardLeft = math.max(
    minCardLeft,
    screenW - padRight - edgeMargin - cardWidth,
  );
  final double cardLeft = (safeAnchor.right - cardWidth).clamp(
    minCardLeft,
    maxCardLeft,
  );

  // 最大高度严格限制在 min(screenHeight * 0.62, 420)，并受限于锚点上下剩余安全区。
  final double specHeightCap = math.min(screenH * 0.62, 420.0);
  final double belowTop = safeAnchor.bottom + bridgeGap;
  final double belowAvailable = screenH - padBottom - edgeMargin - belowTop;
  final double aboveAvailable =
      safeAnchor.top - bridgeGap - (padTop + edgeMargin);

  final bool opensAbove =
      belowAvailable < 120.0 && aboveAvailable > belowAvailable;
  final double availableVertical = math.max(
    72.0,
    opensAbove ? aboveAvailable : belowAvailable,
  );
  final double maxCardHeight = math.min(specHeightCap, availableVertical);
  final double cardTop = opensAbove
      ? math.max(padTop + edgeMargin, safeAnchor.top - bridgeGap - maxCardHeight)
      : belowTop;

  return LiquidPulloutMenuGeometry(
    anchorRect: safeAnchor,
    cardLeft: cardLeft,
    cardTop: cardTop,
    cardWidth: cardWidth,
    maxCardHeight: maxCardHeight,
    bridgeGap: bridgeGap,
    opensAbove: opensAbove,
    screenSize: safeScreen,
  );
}

/// 构造圆钮、粘连液滴桥接弧线与 22dp 圆角浮卡的一体化无缝液态轮廓路径。
///
/// 全程采用单一闭合平滑外轮廓 `arcTo` + `cubicTo` 一笔绘成，零 `Path.combine` 布尔运算开销，
/// 保障 120Hz 弹开/吸回全帧顺滑。
Path buildLiquidPulloutUnifiedPath({
  required Offset knobCenter,
  required double knobRadius,
  required Rect cardRect,
  required double cardRadius,
  required double progress,
  required bool opensAbove,
}) {
  final Path knobPath = Path()
    ..addOval(Rect.fromCircle(center: knobCenter, radius: knobRadius));
  final double unitP = progress.clamp(0.0, 1.0);
  if (unitP <= 0.03 || cardRect.width <= 4.0 || cardRect.height <= 4.0) {
    return knobPath;
  }

  final double safeRadius = cardRadius.clamp(
    0.0,
    math.min(cardRect.width * 0.5, cardRect.height * 0.5),
  );

  // 当浮卡与圆钮处于垂直衔接态且水平范围相近时，构造单一闭合平滑液滴外轮廓。
  final bool horizontalAligned =
      knobCenter.dx >= cardRect.left - knobRadius * 0.5 &&
      knobCenter.dx <= cardRect.right + knobRadius * 0.5;
  final double verticalGap = opensAbove
      ? (knobCenter.dy - knobRadius) - cardRect.bottom
      : cardRect.top - (knobCenter.dy + knobRadius);

  if (!horizontalAligned || verticalGap > 48.0 || unitP < 0.10) {
    return Path()
      ..addOval(Rect.fromCircle(center: knobCenter, radius: knobRadius))
      ..addRRect(
        RRect.fromRectAndRadius(cardRect, Radius.circular(safeRadius)),
      );
  }

  final double cx = knobCenter.dx;
  final double cy = knobCenter.dy;
  final double r = knobRadius;
  final double left = cardRect.left;
  final double right = cardRect.right;
  final double top = cardRect.top;
  final double bottom = cardRect.bottom;

  final bool flushRight = (cx + r) >= (right - safeRadius - 2.0);
  final bool flushLeft = (cx - r) <= (left + safeRadius + 2.0);
  final double alphaL = flushLeft ? 0.90 : 0.62;
  final double alphaR = flushRight ? 0.90 : 0.62;
  final double maxCosAlpha = math.max(math.cos(alphaL), math.cos(alphaR));

  // 动画早期卡片边缘尚未离开圆钮接点外侧（cy ± r*0.90 且距接点 >= 1.5dp）或宽度过窄时，
  // 用单一连续平滑圆角外包络过渡，彻底避免颈部贝塞尔曲线倒折自交（零 PathOps）。
  final bool deeplyOverlapped = !opensAbove
      ? top < math.max(cy + r * 0.90, cy + r * maxCosAlpha + 1.5)
      : bottom > math.min(cy - r * 0.90, cy - r * maxCosAlpha - 1.5);
  if (deeplyOverlapped || cardRect.width < r * 2.1 || cardRect.height < safeRadius * 2.0 + 2.0) {
    final Rect envelope = Rect.fromLTRB(
      math.min(left, cx - r),
      math.min(top, cy - r),
      math.max(right, cx + r),
      math.max(bottom, cy + r),
    );
    final double envR = math.min(
      math.max(r, safeRadius),
      math.min(envelope.width * 0.5, envelope.height * 0.5),
    );
    return Path()
      ..addRRect(RRect.fromRectAndRadius(envelope, Radius.circular(envR)));
  }

  final double neckJoinStrength = ((unitP - 0.10) / 0.90).clamp(0.0, 1.0);
  final double leftAvailable = math.max(6.0, cx - left);
  final double rightAvailable = math.max(6.0, right - cx);
  final double leftShoulder = math.min(24.0, leftAvailable * 0.45);
  final double rightShoulder = math.min(24.0, rightAvailable * 0.45);
  final double waistHalf = r * (0.34 + 0.14 * (1.0 - neckJoinStrength));

  final double baseLeftX = (cx - leftShoulder).clamp(
    left + safeRadius,
    math.max(left + safeRadius, cx - r * 0.45),
  );
  final double baseRightX = (cx + rightShoulder).clamp(
    math.min(cx + r * 0.45, right - safeRadius),
    right - safeRadius,
  );
  final double waistLeftX = (cx - waistHalf).clamp(
    math.min(baseLeftX, cx - 2.0),
    math.max(baseLeftX, cx - 2.0),
  );
  final double waistRightX = (cx + waistHalf).clamp(
    math.min(cx + 2.0, baseRightX),
    math.max(cx + 2.0, baseRightX),
  );

  final Path path = Path();
  final Rect knobBounds = Rect.fromCircle(center: knobCenter, radius: r);

  if (!opensAbove) {
    // 向下展开：顺时针一笔画完 圆钮优弧 → 右凹腰 → 浮卡右/下/左/左上 → 左凹腰 → 闭环
    final double aL = math.pi * 0.5 + alphaL;
    final double aR = math.pi * 0.5 - alphaR;
    final double knobLX = cx + r * math.cos(aL);
    final double knobLY = cy + r * math.sin(aL);
    final double knobRX = cx + r * math.cos(aR);
    final double knobRY = cy + r * math.sin(aR);

    path
      ..moveTo(knobLX, knobLY)
      ..arcTo(knobBounds, aL, 2.0 * math.pi - alphaL - alphaR, false);

    if (flushRight) {
      final double targetY = top + safeRadius;
      final double spanY = math.max(2.0, targetY - knobRY);
      final double pinchX = math.min(right, knobRX + (right - knobRX) * 0.16);
      path.cubicTo(
        pinchX,
        knobRY + spanY * 0.42,
        right,
        knobRY + spanY * 0.68,
        right,
        targetY,
      );
    } else {
      final double spanY = math.max(2.0, top - knobRY);
      path
        ..cubicTo(
          waistRightX,
          knobRY + spanY * 0.44,
          waistRightX,
          top - spanY * 0.16,
          baseRightX,
          top,
        )
        ..lineTo(right - safeRadius, top)
        ..arcToPoint(
          Offset(right, top + safeRadius),
          radius: Radius.circular(safeRadius),
        );
    }

    path
      ..lineTo(right, bottom - safeRadius)
      ..arcToPoint(
        Offset(right - safeRadius, bottom),
        radius: Radius.circular(safeRadius),
      )
      ..lineTo(left + safeRadius, bottom)
      ..arcToPoint(
        Offset(left, bottom - safeRadius),
        radius: Radius.circular(safeRadius),
      )
      ..lineTo(left, top + safeRadius);

    if (flushLeft) {
      final double startY = top + safeRadius;
      final double spanY = math.max(2.0, startY - knobLY);
      final double pinchX = math.max(left, knobLX - (knobLX - left) * 0.16);
      path.cubicTo(
        left,
        knobLY + spanY * 0.68,
        pinchX,
        knobLY + spanY * 0.42,
        knobLX,
        knobLY,
      );
    } else {
      final double spanY = math.max(2.0, top - knobLY);
      path.arcToPoint(
        Offset(left + safeRadius, top),
        radius: Radius.circular(safeRadius),
      );
      if (baseLeftX > left + safeRadius + 0.5) {
        path.lineTo(baseLeftX, top);
      }
      path.cubicTo(
        waistLeftX,
        top - spanY * 0.16,
        waistLeftX,
        knobLY + spanY * 0.44,
        knobLX,
        knobLY,
      );
    }

    path.close();
    return path;
  } else {
    // 向上展开（圆钮在浮卡下方）：顺时针一笔画完 圆钮下优弧 → 左凹腰 → 浮卡左/上/右/右下 → 右凹腰 → 闭环
    final double aR = -math.pi * 0.5 + alphaR;
    final double aL = -math.pi * 0.5 - alphaL;
    final double knobRX = cx + r * math.cos(aR);
    final double knobRY = cy + r * math.sin(aR);
    final double knobLX = cx + r * math.cos(aL);
    final double knobLY = cy + r * math.sin(aL);

    path
      ..moveTo(knobRX, knobRY)
      ..arcTo(knobBounds, aR, 2.0 * math.pi - alphaL - alphaR, false);

    if (flushLeft) {
      final double targetY = bottom - safeRadius;
      final double spanY = math.max(2.0, knobLY - targetY);
      final double pinchX = math.max(left, knobLX - (knobLX - left) * 0.16);
      path.cubicTo(
        pinchX,
        knobLY - spanY * 0.42,
        left,
        knobLY - spanY * 0.68,
        left,
        targetY,
      );
    } else {
      final double spanY = math.max(2.0, knobLY - bottom);
      path
        ..cubicTo(
          waistLeftX,
          knobLY - spanY * 0.44,
          waistLeftX,
          bottom + spanY * 0.16,
          baseLeftX,
          bottom,
        )
        ..lineTo(left + safeRadius, bottom)
        ..arcToPoint(
          Offset(left, bottom - safeRadius),
          radius: Radius.circular(safeRadius),
        );
    }

    path
      ..lineTo(left, top + safeRadius)
      ..arcToPoint(
        Offset(left + safeRadius, top),
        radius: Radius.circular(safeRadius),
      )
      ..lineTo(right - safeRadius, top)
      ..arcToPoint(
        Offset(right, top + safeRadius),
        radius: Radius.circular(safeRadius),
      )
      ..lineTo(right, bottom - safeRadius);

    if (flushRight) {
      final double startY = bottom - safeRadius;
      final double spanY = math.max(2.0, knobRY - startY);
      final double pinchX = math.min(right, knobRX + (right - knobRX) * 0.16);
      path.cubicTo(
        right,
        knobRY - spanY * 0.68,
        pinchX,
        knobRY - spanY * 0.42,
        knobRX,
        knobRY,
      );
    } else {
      final double spanY = math.max(2.0, knobRY - bottom);
      path.arcToPoint(
        Offset(right - safeRadius, bottom),
        radius: Radius.circular(safeRadius),
      );
      if (baseRightX < right - safeRadius - 0.5) {
        path.lineTo(baseRightX, bottom);
      }
      path.cubicTo(
        waistRightX,
        bottom + spanY * 0.16,
        waistRightX,
        knobRY - spanY * 0.44,
        knobRX,
        knobRY,
      );
    }

    path.close();
    return path;
  }
}

/// 在全屏看图页右上角「更多操作」圆钮处原地拉出磨砂液态吸附轻菜单。
///
/// - 紧贴 [anchorKey]（或 [anchorRect]）原点弹簧拉展，圆钮图标同步平滑变为 `×`；
/// - 顶部优先展示最多 4 项高频动作（`isPrimary: true`），下方以 `0.6px` 细分隔线收纳其余全部既有动作；
/// - 关闭时沿右上角锚点弹性吸回圆钮（`reduceMotion` 下切换为简洁淡出微缩）；
/// - 屏幕旋转、折叠屏形态变化或退出页面时零崩溃安全收起，绝无残留 Overlay。
Future<T?> showLiquidPulloutMenu<T>({
  required BuildContext context,
  required AdaptivePhotoTheme theme,
  required List<LiquidPulloutMenuAction> actions,
  List<LiquidPulloutMenuAction> topQuickActions = const <LiquidPulloutMenuAction>[],
  List<LiquidPulloutMenuAction> bottomSplitActions = const <LiquidPulloutMenuAction>[],
  GlobalKey? anchorKey,
  Rect? anchorRect,
  bool dismissOnViewportResize = true,
  bool enableBlur = true,
  bool useRootNavigator = false,
  String semanticRouteLabel = '更多操作菜单',
  int maxPrimaryActions = 4,
  LiquidGlassBackdropMetrics? backdropMetrics,
  String? backdropImagePath,
  Rect backdropSampleRegion = const Rect.fromLTWH(0.32, 0.08, 0.66, 0.58),
  LiquidGlassBackdropMetrics? canvasBlendBackdrop,
  double canvasBlendWeight = 0.0,
}) {
  if (actions.isEmpty && topQuickActions.isEmpty && bottomSplitActions.isEmpty) {
    return Future<T?>.value(null);
  }
  final Rect? resolvedAnchorRect = _resolveGlobalRect(anchorKey) ?? anchorRect;
  final bool reduceMotion = AppMotion.reduceMotionOf(context);
  return Navigator.of(context, rootNavigator: useRootNavigator).push<T>(
    _LiquidPulloutMenuRoute<T>(
      theme: theme,
      actions: actions,
      topQuickActions: topQuickActions,
      bottomSplitActions: bottomSplitActions,
      anchorKey: anchorKey,
      initialAnchorRect: resolvedAnchorRect,
      reduceMotion: reduceMotion,
      dismissOnViewportResize: dismissOnViewportResize,
      enableBlur: enableBlur,
      semanticRouteLabel: semanticRouteLabel,
      maxPrimaryActions: maxPrimaryActions,
      backdropMetrics: backdropMetrics,
      backdropImagePath: backdropImagePath,
      backdropSampleRegion: backdropSampleRegion,
      canvasBlendBackdrop: canvasBlendBackdrop,
      canvasBlendWeight: canvasBlendWeight,
    ),
  );
}

Rect? _resolveGlobalRect(GlobalKey? key) {
  final BuildContext? ctx = key?.currentContext;
  if (ctx == null || !ctx.mounted) return null;
  final RenderObject? ro = ctx.findRenderObject();
  if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;
  final Offset origin = ro.localToGlobal(Offset.zero);
  final Size size = ro.size;
  if (!origin.dx.isFinite ||
      !origin.dy.isFinite ||
      !size.width.isFinite ||
      !size.height.isFinite ||
      size.isEmpty) {
    return null;
  }
  return origin & size;
}

class _LiquidPulloutMenuRoute<T> extends PopupRoute<T> {
  _LiquidPulloutMenuRoute({
    required this.theme,
    required this.actions,
    required this.topQuickActions,
    required this.bottomSplitActions,
    required this.anchorKey,
    required this.initialAnchorRect,
    required this.reduceMotion,
    required this.dismissOnViewportResize,
    required this.enableBlur,
    required this.semanticRouteLabel,
    required this.maxPrimaryActions,
    this.backdropMetrics,
    this.backdropImagePath,
    this.backdropSampleRegion = const Rect.fromLTWH(0.32, 0.08, 0.66, 0.58),
    this.canvasBlendBackdrop,
    this.canvasBlendWeight = 0.0,
  });

  final AdaptivePhotoTheme theme;
  final List<LiquidPulloutMenuAction> actions;
  final List<LiquidPulloutMenuAction> topQuickActions;
  final List<LiquidPulloutMenuAction> bottomSplitActions;
  final GlobalKey? anchorKey;
  final Rect? initialAnchorRect;
  final bool reduceMotion;
  final bool dismissOnViewportResize;
  final bool enableBlur;
  final String semanticRouteLabel;
  final int maxPrimaryActions;
  final LiquidGlassBackdropMetrics? backdropMetrics;
  final String? backdropImagePath;
  final Rect backdropSampleRegion;
  final LiquidGlassBackdropMetrics? canvasBlendBackdrop;
  final double canvasBlendWeight;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => '关闭更多操作';

  @override
  Duration get transitionDuration => reduceMotion
      ? AppMotion.reducedMotionFade
      : const Duration(milliseconds: 270);

  @override
  Duration get reverseTransitionDuration => reduceMotion
      ? AppMotion.reducedMotionFade
      : const Duration(milliseconds: 200);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return LiquidPulloutMenu(
      theme: theme,
      actions: actions,
      topQuickActions: topQuickActions,
      bottomSplitActions: bottomSplitActions,
      animation: animation,
      anchorKey: anchorKey,
      initialAnchorRect: initialAnchorRect,
      dismissOnViewportResize: dismissOnViewportResize,
      enableBlur: enableBlur,
      semanticRouteLabel: semanticRouteLabel,
      maxPrimaryActions: maxPrimaryActions,
      backdropMetrics: backdropMetrics,
      backdropImagePath: backdropImagePath,
      backdropSampleRegion: backdropSampleRegion,
      canvasBlendBackdrop: canvasBlendBackdrop,
      canvasBlendWeight: canvasBlendWeight,
      onRequestDismiss: () {
        if (isCurrent) {
          Navigator.of(context).pop();
        }
      },
    );
  }
}

/// 液态吸附轻菜单核心展示舞台（可由 [showLiquidPulloutMenu] 承载，也可在单测中独立挂载检验）。
class LiquidPulloutMenu extends StatefulWidget {
  const LiquidPulloutMenu({
    super.key,
    required this.theme,
    required this.actions,
    this.topQuickActions = const <LiquidPulloutMenuAction>[],
    this.bottomSplitActions = const <LiquidPulloutMenuAction>[],
    required this.animation,
    required this.onRequestDismiss,
    this.anchorKey,
    this.initialAnchorRect,
    this.dismissOnViewportResize = true,
    this.enableBlur = true,
    this.semanticRouteLabel = '更多操作菜单',
    this.maxPrimaryActions = 4,
    this.backdropMetrics,
    this.backdropImagePath,
    this.backdropSampleRegion = const Rect.fromLTWH(0.32, 0.08, 0.66, 0.58),
    this.canvasBlendBackdrop,
    this.canvasBlendWeight = 0.0,
  });

  final AdaptivePhotoTheme theme;
  final List<LiquidPulloutMenuAction> actions;
  final List<LiquidPulloutMenuAction> topQuickActions;
  final List<LiquidPulloutMenuAction> bottomSplitActions;
  final Animation<double> animation;
  final VoidCallback onRequestDismiss;
  final GlobalKey? anchorKey;
  final Rect? initialAnchorRect;
  final bool dismissOnViewportResize;
  final bool enableBlur;
  final String semanticRouteLabel;
  final int maxPrimaryActions;
  final LiquidGlassBackdropMetrics? backdropMetrics;
  final String? backdropImagePath;
  final Rect backdropSampleRegion;
  final LiquidGlassBackdropMetrics? canvasBlendBackdrop;
  final double canvasBlendWeight;

  /// 浮卡圆角半径（规格固定 22dp）。
  static const double cardCornerRadius = 22.0;

  @override
  State<LiquidPulloutMenu> createState() => _LiquidPulloutMenuState();
}

class _LiquidPulloutMenuState extends State<LiquidPulloutMenu> {
  static const SpringDescription _pulloutSpring = SpringDescription(
    mass: 1.0,
    stiffness: 320.0,
    damping: 22.0,
  );

  late final _SpringCurve _openCurve = _SpringCurve(_pulloutSpring);
  static const _SuctionReverseCurve _reverseCurve = _SuctionReverseCurve();
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _measuredContentKey = GlobalKey();
  final ValueNotifier<double> _contentOpacityNotifier = ValueNotifier<double>(
    1.0,
  );
  late final Animation<double> _contentOpacityAnimation =
      Animation<double>.fromValueListenable(_contentOpacityNotifier);
  double? _measuredCardHeight;
  bool _showBottomScrollFade = false;
  Size? _initialViewportSize;
  bool _resizeDismissScheduled = false;
  bool _actionDispatched = false;
  LiquidGlassBackdropMetrics? _sampledBackdrop;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_updateBottomScrollFade);
    _scheduleMeasureContentHeight();
    _initBackdropSampling();
  }

  void _initBackdropSampling() {
    final String? path = widget.backdropImagePath;
    if (path == null || path.trim().isEmpty) return;
    final LiquidGlassBackdropMetrics? cached =
        LiquidGlassBackdropSampler.cachedFor(
          path,
          region: widget.backdropSampleRegion,
        );
    if (cached != null) {
      _sampledBackdrop = _applyCanvasBlend(cached);
      return;
    }
    unawaited(() async {
      final LiquidGlassBackdropMetrics? sampled =
          await LiquidGlassBackdropSampler.sampleFromPath(
            path,
            region: widget.backdropSampleRegion,
          );
      if (!mounted || sampled == null) return;
      final LiquidGlassBackdropMetrics resolved = _applyCanvasBlend(sampled);
      setState(() => _sampledBackdrop = resolved);
    }());
  }

  LiquidGlassBackdropMetrics _applyCanvasBlend(
    LiquidGlassBackdropMetrics raw,
  ) {
    final LiquidGlassBackdropMetrics? canvas = widget.canvasBlendBackdrop;
    if (canvas == null || widget.canvasBlendWeight <= 0.01) {
      return raw;
    }
    return raw.blendWith(canvas, widget.canvasBlendWeight);
  }

  LiquidGlassBackdropMetrics? get _effectiveBackdropMetrics {
    if (_sampledBackdrop != null) return _sampledBackdrop;
    final LiquidGlassBackdropMetrics? initial = widget.backdropMetrics;
    if (initial == null) return null;
    return _applyCanvasBlend(initial);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_updateBottomScrollFade);
    _scrollController.dispose();
    _contentOpacityNotifier.dispose();
    super.dispose();
  }

  void _updateBottomScrollFade() {
    if (!mounted || !_scrollController.hasClients) return;
    final ScrollPosition pos = _scrollController.position;
    final bool hasMoreBelow =
        pos.maxScrollExtent > 2.0 && pos.pixels < pos.maxScrollExtent - 2.0;
    if (hasMoreBelow != _showBottomScrollFade) {
      setState(() => _showBottomScrollFade = hasMoreBelow);
    }
  }

  @override
  void didUpdateWidget(covariant LiquidPulloutMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.actions.length != widget.actions.length ||
        oldWidget.topQuickActions.length != widget.topQuickActions.length ||
        oldWidget.bottomSplitActions.length !=
            widget.bottomSplitActions.length) {
      _scheduleMeasureContentHeight();
    }
  }

  void _scheduleMeasureContentHeight() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final RenderObject? ro =
          _measuredContentKey.currentContext?.findRenderObject();
      if (ro is RenderBox && ro.hasSize && ro.attached) {
        final double h = ro.size.height;
        if (h.isFinite &&
            h > 20.0 &&
            (_measuredCardHeight == null ||
                (_measuredCardHeight! - h).abs() > 0.5)) {
          setState(() => _measuredCardHeight = h);
        }
      }
      _updateBottomScrollFade();
    });
  }

  void _checkViewportResize(Size currentSize) {
    if (!widget.dismissOnViewportResize) return;
    final Size? initial = _initialViewportSize;
    if (initial == null) {
      _initialViewportSize = currentSize;
      return;
    }
    final bool changed =
        (initial.width - currentSize.width).abs() > 1.0 ||
        (initial.height - currentSize.height).abs() > 1.0;
    if (changed && !_resizeDismissScheduled) {
      _resizeDismissScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        widget.onRequestDismiss();
      });
    }
  }

  void _handleCloseTap() {
    if (_actionDispatched) return;
    HapticsService.instance.trigger(HapticCue.lightTap);
    widget.onRequestDismiss();
  }

  void _handleActionTap(LiquidPulloutMenuAction action) {
    if (_actionDispatched) return;
    _actionDispatched = true;
    HapticsService.instance.trigger(HapticCue.lightTap);
    widget.onRequestDismiss();
    // 退场后通过微任务调度动作回调，避免与当前弹出路由 pop 产生同步焦点/路由栈竞态。
    unawaited(Future<void>.microtask(action.onTap));
  }

  double _evaluatePulloutProgress(double raw, bool isReversing, bool reduce) {
    final double clamped = raw.clamp(0.0, 1.0);
    if (reduce) {
      return Curves.easeOut.transform(clamped);
    }
    if (isReversing) {
      // 关闭时沿右上角锚点干脆弹性吸回圆钮（无底部停滞）。
      return _reverseCurve.transform(clamped);
    }
    return _openCurve.transform(clamped);
  }

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final EdgeInsets rawSafePadding = MediaQuery.paddingOf(context);
    final double keyboardBottom = MediaQuery.viewInsetsOf(context).bottom;
    final EdgeInsets safePadding = rawSafePadding.copyWith(
      bottom: math.max(rawSafePadding.bottom, keyboardBottom),
    );
    final double textScale = MediaQuery.textScalerOf(context)
        .scale(1.0)
        .clamp(1.0, 2.0);
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    _checkViewportResize(screenSize);

    final Rect? liveAnchorRect =
        _resolveGlobalRect(widget.anchorKey) ?? widget.initialAnchorRect;
    final LiquidPulloutMenuGeometry geo = computeLiquidPulloutMenuGeometry(
      screenSize: screenSize,
      safePadding: safePadding,
      anchorRect: liveAnchorRect,
    );

    final List<LiquidPulloutMenuAction> primaryActions =
        <LiquidPulloutMenuAction>[];
    final List<LiquidPulloutMenuAction> secondaryActions =
        <LiquidPulloutMenuAction>[];
    final int primaryCap = widget.maxPrimaryActions.clamp(0, widget.actions.length);
    for (final LiquidPulloutMenuAction item in widget.actions) {
      if (item.isPrimary && primaryActions.length < primaryCap) {
        primaryActions.add(item);
      } else {
        secondaryActions.add(item);
      }
    }
    // 若调用方未显式标记 isPrimary，则自动取前 maxPrimaryActions 项作为顶部高频区。
    if (primaryActions.isEmpty && widget.actions.isNotEmpty) {
      final int split = math.min(primaryCap, widget.actions.length);
      primaryActions.addAll(widget.actions.take(split));
      secondaryActions
        ..clear()
        ..addAll(widget.actions.skip(split));
    }

    final AdaptivePhotoTheme theme = widget.theme;
    final LiquidGlassBackdropMetrics? activeBackdrop =
        _effectiveBackdropMetrics;
    final bool blurEnabled = widget.enableBlur && !reduceMotion;
    final AdaptiveLiquidGlassStyle steadyGlass =
        resolveAdaptiveLiquidGlassStyle(
          theme: theme,
          backdrop: activeBackdrop,
          blurActive: blurEnabled,
        );
    final AdaptiveLiquidGlassStyle motionGlass =
        resolveAdaptiveLiquidGlassStyle(
          theme: theme,
          backdrop: activeBackdrop,
          blurActive: false,
        );
    final Color barrierColor = steadyGlass.barrierColor;

    // 预估首帧卡片高度按有效 textScale 缩放，消除 1.5x 大字号首帧背景框偏矮突跳。
    final List<LiquidPulloutMenuAction> topQuick = widget.topQuickActions;
    final List<LiquidPulloutMenuAction> bottomSplit = widget.bottomSplitActions;
    final bool compactSpacing =
        topQuick.isNotEmpty || bottomSplit.isNotEmpty;
    final double estQuickRowH = topQuick.isNotEmpty
        ? math.max(44.0, 38.0 * textScale) +
              (widget.actions.isNotEmpty || bottomSplit.isNotEmpty ? 4.0 : 0.0)
        : 0.0;
    final double estPrimaryRowH = math.max(44.0, 38.0 * textScale);
    final double estSecondaryRowH = math.max(44.0, 36.0 * textScale);
    final double estBottomSplitH = bottomSplit.isNotEmpty
        ? math.max(44.0, 38.0 * textScale) +
              (widget.actions.isNotEmpty ? 4.0 : 0.0)
        : 0.0;
    final double estimatedHeight =
        (compactSpacing ? 4.0 : 12.0) +
        estQuickRowH +
        primaryActions.length * estPrimaryRowH +
        (primaryActions.isNotEmpty && secondaryActions.isNotEmpty
            ? (compactSpacing ? 3.0 : 9.0)
            : 0.0) +
        secondaryActions.length * estSecondaryRowH +
        estBottomSplitH;
    final double targetCardHeight =
        (_measuredCardHeight ?? estimatedHeight).clamp(56.0, geo.maxCardHeight);
    final double actualCardTop = geo.opensAbove
        ? math.max(
            safePadding.top + 12.0,
            geo.anchorRect.top - geo.bridgeGap - targetCardHeight,
          )
        : geo.cardTop;
    final Rect fullCardRect = Rect.fromLTWH(
      geo.cardLeft,
      actualCardTop,
      geo.cardWidth,
      targetCardHeight,
    );

    final bool hasOverflowEstimate =
        (_measuredCardHeight ?? estimatedHeight) > geo.maxCardHeight + 2.0;
    final bool effectiveShowScrollFade = _scrollController.hasClients
        ? _showBottomScrollFade
        : hasOverflowEstimate;

    final Widget menuScrollContent = Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: geo.cardWidth,
          maxWidth: geo.cardWidth,
          maxHeight: geo.maxCardHeight,
        ),
        child: Stack(
          children: <Widget>[
            NotificationListener<ScrollMetricsNotification>(
              onNotification: (_) {
                _updateBottomScrollFade();
                return false;
              },
              child: SingleChildScrollView(
                key: const Key('liquid_pullout_menu_scroll_view'),
                controller: _scrollController,
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                child: Padding(
                  key: _measuredContentKey,
                  padding: EdgeInsets.symmetric(
                    vertical: compactSpacing ? 2.0 : 6.0,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (topQuick.isNotEmpty) ...<Widget>[
                        Padding(
                          key: const Key('liquid_menu_top_quick_row'),
                          padding: const EdgeInsets.fromLTRB(6.0, 0.0, 6.0, 1.0),
                          child: Row(
                            children: <Widget>[
                              for (int i = 0; i < topQuick.length; i++) ...<Widget>[
                                if (i > 0) const SizedBox(width: 4.0),
                                Expanded(
                                  child: _LiquidQuickTileButton(
                                    action: topQuick[i],
                                    glass: steadyGlass,
                                    onPressed: () =>
                                        _handleActionTap(topQuick[i]),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (widget.actions.isNotEmpty || bottomSplit.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14.0,
                              vertical: 1.0,
                            ),
                            child: Container(
                              height: 0.6,
                              color: steadyGlass.dividerColor,
                            ),
                          ),
                      ],
                      for (final LiquidPulloutMenuAction action
                          in primaryActions)
                        _LiquidMenuActionRow(
                          action: action,
                          glass: steadyGlass,
                          compact: false,
                          dense: compactSpacing,
                          onPressed: () => _handleActionTap(action),
                          onInlinePressed: _handleActionTap,
                        ),
                      if (primaryActions.isNotEmpty &&
                          secondaryActions.isNotEmpty) ...<Widget>[
                        Padding(
                          key: const Key('liquid_pullout_menu_divider'),
                          padding: EdgeInsets.symmetric(
                            horizontal: 14.0,
                            vertical: compactSpacing ? 1.0 : 4.0,
                          ),
                          child: Container(
                            height: 0.6,
                            color: steadyGlass.dividerColor,
                          ),
                        ),
                      ],
                      for (final LiquidPulloutMenuAction action
                          in secondaryActions)
                        _LiquidMenuActionRow(
                          action: action,
                          glass: steadyGlass,
                          compact: true,
                          dense: compactSpacing,
                          onPressed: () => _handleActionTap(action),
                          onInlinePressed: _handleActionTap,
                        ),
                      if (bottomSplit.isNotEmpty) ...<Widget>[
                        if (widget.actions.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14.0,
                              vertical: 1.0,
                            ),
                            child: Container(
                              height: 0.6,
                              color: steadyGlass.dividerColor,
                            ),
                          ),
                        Padding(
                          key: const Key('liquid_menu_bottom_split_row'),
                          padding: const EdgeInsets.fromLTRB(5.0, 1.0, 5.0, 0.0),
                          child: Row(
                            children: <Widget>[
                              for (int i = 0; i < bottomSplit.length; i++) ...<Widget>[
                                if (i > 0) const SizedBox(width: 4.0),
                                Expanded(
                                  child: _LiquidSplitBottomButton(
                                    action: bottomSplit[i],
                                    glass: steadyGlass,
                                    onPressed: () =>
                                        _handleActionTap(bottomSplit[i]),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            // 列表溢出时的 14dp 底部柔雾渐隐滚动暗示（与自适应玻璃底色同源，绝不泛白边、不遮挡点击）
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 14.0,
              child: IgnorePointer(
                child: AnimatedOpacity(
                  key: const Key('liquid_pullout_menu_scroll_fade'),
                  opacity: effectiveShowScrollFade ? 1.0 : 0.0,
                  duration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 160),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[
                          steadyGlass.scrollFadeColor.withValues(alpha: 0.0),
                          steadyGlass.scrollFadeColor.withValues(alpha: 0.92),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );

    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: widget.semanticRouteLabel,
      child: AnimatedBuilder(
        animation: widget.animation,
        child: menuScrollContent,
        builder: (context, menuChild) {
          final double raw = widget.animation.value.clamp(0.0, 1.0);
          final bool isReversing =
              widget.animation.status == AnimationStatus.reverse;
          final double springP = _evaluatePulloutProgress(
            raw,
            isReversing,
            reduceMotion,
          );
          final double unitP = springP.clamp(0.0, 1.0);

          // 计算实时动画态卡片矩形：非 reduceMotion 从锚点圆钮原地弹性拉展；reduceMotion 简洁微缩淡入。
          final Rect animatedCardRect = _interpolateCardRect(
            fullCardRect: fullCardRect,
            knobCenter: geo.knobCenter,
            knobRadius: geo.knobRadius,
            opensAbove: geo.opensAbove,
            progress: springP,
            reduceMotion: reduceMotion,
          );

          final double animatedRadius = reduceMotion
              ? LiquidPulloutMenu.cardCornerRadius
              : ui.lerpDouble(
                  geo.knobRadius,
                  LiquidPulloutMenu.cardCornerRadius,
                  unitP,
                )!;

          final Path unifiedPath = buildLiquidPulloutUnifiedPath(
            knobCenter: geo.knobCenter,
            knobRadius: geo.knobRadius,
            cardRect: animatedCardRect,
            cardRadius: animatedRadius,
            progress: reduceMotion ? 1.0 : springP,
            opensAbove: geo.opensAbove,
          );

          final double surfaceOpacity = reduceMotion
              ? unitP
              : (raw / 0.25).clamp(0.0, 1.0);
          final double contentOpacity = reduceMotion
              ? unitP
              : ((unitP - 0.18) / 0.64).clamp(0.0, 1.0);
          _contentOpacityNotifier.value = contentOpacity;

          // 微弱透视缩放弹簧矩阵（仅非 reduceMotion 时附加，增强液态拉展空间感）。
          final double contentScaleX = reduceMotion
              ? ui.lerpDouble(0.96, 1.0, unitP)!
              : (animatedCardRect.width / math.max(1.0, fullCardRect.width))
                    .clamp(0.20, 1.06);
          final double contentScaleY = reduceMotion
              ? ui.lerpDouble(0.96, 1.0, unitP)!
              : (animatedCardRect.height / math.max(1.0, fullCardRect.height))
                    .clamp(0.16, 1.06);
          final double tiltX = reduceMotion
              ? 0.0
              : (1.0 - unitP) * (geo.opensAbove ? 0.11 : -0.11);

          final Matrix4 contentTransform = Matrix4.identity()
            ..setEntry(3, 2, 0.0011)
            ..rotateX(tiltX)
            ..scaleByDouble(contentScaleX, contentScaleY, 1.0, 1.0);

          final double relPivotX =
              ((geo.knobCenter.dx - fullCardRect.left) /
                      math.max(1.0, fullCardRect.width))
                  .clamp(0.08, 0.92);
          final Alignment contentTransformAlign = Alignment(
            relPivotX * 2.0 - 1.0,
            geo.opensAbove ? 1.0 : -1.0,
          );

          // 展开静止落定后在最小裁切包围盒内启用真实自适应毛玻璃模糊；
          // 拉展/吸回动画期 0 实时模糊并平滑衔接更稳重的半透底色，兼顾 120Hz 满帧与玻璃通透感。
          final bool shouldBlur =
              blurEnabled &&
              widget.animation.status == AnimationStatus.completed;
          final AdaptiveLiquidGlassStyle frameGlass = shouldBlur
              ? steadyGlass
              : motionGlass;

          // 收紧渲染层至锚点+浮卡最小包围盒（外扩 18dp 容阴影），避免全屏绘制与全屏离屏层。
          final Rect rawPathBounds = unifiedPath.getBounds();
          final Rect screenBounds = Offset.zero & screenSize;
          final Rect surfaceBounds = rawPathBounds
              .inflate(18.0)
              .intersect(screenBounds);
          final Rect safeSurfaceBounds =
              (surfaceBounds.width > 1.0 && surfaceBounds.height > 1.0)
              ? surfaceBounds
              : screenBounds;
          final Path localUnifiedPath = unifiedPath.shift(
            -safeSurfaceBounds.topLeft,
          );
          final double effectiveSurfaceIntensity = unitP * surfaceOpacity;

          return Stack(
            key: const Key('liquid_pullout_menu_overlay'),
            fit: StackFit.expand,
            children: <Widget>[
              // 极克制暗房焦点柔暗遮罩，点击任意空白处沿右上角锚点弹性吸回。
              Positioned.fill(
                child: GestureDetector(
                  key: const Key('liquid_pullout_menu_barrier'),
                  behavior: HitTestBehavior.opaque,
                  onTap: _handleCloseTap,
                  child: ColoredBox(
                    color: barrierColor.withValues(
                      alpha: barrierColor.a * raw,
                    ),
                  ),
                ),
              ),

              // 一体化液态轮廓层：收紧至最小包围盒，展开稳态启用局部裁切真实毛玻璃模糊。
              Positioned.fromRect(
                rect: safeSurfaceBounds,
                child: IgnorePointer(
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      CustomPaint(
                        painter: _LiquidPulloutShadowPainter(
                          path: localUnifiedPath,
                          theme: theme,
                          useDarkGlass: frameGlass.useDarkGlass,
                          intensity: effectiveSurfaceIntensity,
                        ),
                      ),
                      ClipPath(
                        clipper: _UnifiedLiquidPathClipper(localUnifiedPath),
                        child: shouldBlur
                            ? BackdropFilter(
                                key: const Key(
                                  'liquid_pullout_menu_backdrop_blur',
                                ),
                                filter: ui.ImageFilter.blur(
                                  sigmaX: frameGlass.blurSigma,
                                  sigmaY: frameGlass.blurSigma,
                                ),
                                child: _LiquidSurfaceFillLayer(
                                  glass: frameGlass,
                                  opacity: surfaceOpacity,
                                ),
                              )
                            : _LiquidSurfaceFillLayer(
                                glass: frameGlass,
                                opacity: surfaceOpacity,
                              ),
                      ),
                      CustomPaint(
                        painter: _LiquidPulloutBorderPainter(
                          path: localUnifiedPath,
                          glass: frameGlass,
                          intensity: effectiveSurfaceIntensity,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // 浮卡本体区：含 OpticalRimOverlay 顶缘微距高光与纯合成层 FadeTransition 淡入。
              Positioned(
                left: fullCardRect.left,
                top: fullCardRect.top,
                width: fullCardRect.width,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: geo.maxCardHeight),
                  child: Transform(
                    alignment: contentTransformAlign,
                    transform: contentTransform,
                    child: FadeTransition(
                      opacity: _contentOpacityAnimation,
                      child: ClipRRect(
                        key: const Key('liquid_pullout_menu_card'),
                        borderRadius: BorderRadius.circular(
                          LiquidPulloutMenu.cardCornerRadius,
                        ),
                        child: OpticalRimOverlay(
                          theme: theme,
                          borderRadius: LiquidPulloutMenu.cardCornerRadius,
                          strokeWidth: 0.65,
                          child: menuChild!,
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              // 锚点圆钮交互层：精准贴合右上角触发圆钮，图标配色与自适应毛玻璃 100% 统一。
              Positioned.fromRect(
                rect: geo.anchorRect,
                child: Semantics(
                  button: true,
                  excludeSemantics: true,
                  label: '关闭更多操作',
                  child: Tooltip(
                    message: '关闭更多操作',
                    child: GestureDetector(
                      key: const Key('liquid_pullout_menu_close_btn'),
                      behavior: HitTestBehavior.opaque,
                      onTap: _handleCloseTap,
                      child: Center(
                        child: _LiquidMorphCloseIcon(
                          progress: unitP,
                          reduceMotion: reduceMotion,
                          color: steadyGlass.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Rect _interpolateCardRect({
    required Rect fullCardRect,
    required Offset knobCenter,
    required double knobRadius,
    required bool opensAbove,
    required double progress,
    required bool reduceMotion,
  }) {
    if (reduceMotion) {
      return fullCardRect;
    }
    final double p = progress.clamp(0.0, 1.05);
    final double sx = ui.lerpDouble(0.20, 1.0, p)!.clamp(0.14, 1.04);
    final double sy = ui.lerpDouble(0.14, 1.0, p)!.clamp(0.10, 1.05);
    final double curW = fullCardRect.width * sx;
    final double curH = fullCardRect.height * sy;

    final double rawAnchorRatio =
        ((knobCenter.dx - fullCardRect.left) /
                math.max(1.0, fullCardRect.width))
            .clamp(0.0, 1.0);
    final double curLeft = knobCenter.dx - curW * rawAnchorRatio;

    final double curTop;
    if (opensAbove) {
      final double curBottom = ui.lerpDouble(
        knobCenter.dy + knobRadius * 0.2,
        fullCardRect.bottom,
        p,
      )!;
      curTop = curBottom - curH;
    } else {
      curTop = ui.lerpDouble(
        knobCenter.dy - knobRadius * 0.2,
        fullCardRect.top,
        p,
      )!;
    }
    return Rect.fromLTWH(curLeft, curTop, curW, curH);
  }
}

class _LiquidSurfaceFillLayer extends StatelessWidget {
  const _LiquidSurfaceFillLayer({
    required this.glass,
    required this.opacity,
  });

  final AdaptiveLiquidGlassStyle glass;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final double op = opacity.clamp(0.0, 1.0);
    // 单一合成渐变（不再混用 BoxDecoration.color 与 gradient），保留完整毛玻璃底色浓度与顶部光泽层次。
    final Color topColor = glass.surfaceTopColor.withValues(
      alpha: (glass.surfaceTopColor.a * op).clamp(0.0, 1.0),
    );
    final Color midColor = glass.surfaceBaseColor.withValues(
      alpha: (glass.surfaceBaseColor.a * op).clamp(0.0, 1.0),
    );
    final Color bottomColor = glass.surfaceBottomColor.withValues(
      alpha: (glass.surfaceBottomColor.a * op).clamp(0.0, 1.0),
    );
    return DecoratedBox(
      key: const Key('liquid_pullout_menu_surface_fill'),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: const <double>[0.0, 0.32, 1.0],
          colors: <Color>[topColor, midColor, bottomColor],
        ),
      ),
    );
  }
}

class _LiquidMorphCloseIcon extends StatelessWidget {
  const _LiquidMorphCloseIcon({
    required this.progress,
    required this.reduceMotion,
    required this.color,
  });

  final double progress;
  final bool reduceMotion;
  final Color color;

  @override
  Widget build(BuildContext context) {
    if (reduceMotion) {
      return Icon(
        Icons.close_rounded,
        size: 18.0,
        color: color,
      );
    }
    final double p = progress.clamp(0.0, 1.0);
    final double moreAlpha = (1.0 - p * 1.65).clamp(0.0, 1.0);
    final double closeAlpha = ((p - 0.18) / 0.82).clamp(0.0, 1.0);
    return Stack(
      alignment: Alignment.center,
      children: <Widget>[
        if (moreAlpha > 0.01)
          Transform.rotate(
            angle: p * math.pi * 0.5,
            child: Transform.scale(
              scale: 1.0 - 0.25 * p,
              child: Icon(
                Icons.more_horiz_rounded,
                size: 18.5,
                color: color.withValues(alpha: (color.a * moreAlpha).clamp(0.0, 1.0)),
              ),
            ),
          ),
        if (closeAlpha > 0.01)
          Transform.rotate(
            angle: (p - 1.0) * math.pi * 0.5,
            child: Transform.scale(
              scale: 0.72 + 0.28 * p,
              child: Icon(
                Icons.close_rounded,
                size: 18.0,
                color: color.withValues(alpha: (color.a * closeAlpha).clamp(0.0, 1.0)),
              ),
            ),
          ),
      ],
    );
  }
}

class _LiquidMenuActionRow extends StatelessWidget {
  const _LiquidMenuActionRow({
    required this.action,
    required this.glass,
    required this.compact,
    this.dense = false,
    required this.onPressed,
    required this.onInlinePressed,
  });

  final LiquidPulloutMenuAction action;
  final AdaptiveLiquidGlassStyle glass;
  final void Function(LiquidPulloutMenuAction) onInlinePressed;
  final bool compact;
  final bool dense;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final Color textColor = action.isDestructive
        ? glass.dangerColor
        : glass.textPrimary;
    final Color iconColor = action.isDestructive
        ? glass.dangerColor
        : (action.accentTint ? glass.accentColor : glass.iconColor);
    final Color splashColor = action.isDestructive
        ? glass.destructiveSplashColor
        : glass.splashColor;
    final double minRowHeight = dense ? 44.0 : (compact ? 42.0 : 44.0);
    final double vPadding = dense ? 5.0 : (compact ? 7.5 : 9.0);
    final double iconSize = dense
        ? (compact ? 16.5 : 18.0)
        : (compact ? 17.0 : 18.5);
    final double fontSize = dense
        ? (compact ? 13.2 : 13.6)
        : (compact ? 13.5 : 14.0);

    final Widget mainAction = Semantics(
      button: true,
      excludeSemantics: true,
      label: action.semanticLabel ?? action.label,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5.0),
        child: InkWell(
          key: action.key,
          onTap: onPressed,
          borderRadius: BorderRadius.circular(13.0),
          splashColor: splashColor,
          highlightColor: splashColor,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: 44.0, minHeight: minRowHeight),
            child: Padding(
              padding: EdgeInsets.only(
                left: 10.0,
                right: action.inlineActions.isEmpty ? 10.0 : 0.0,
                top: vPadding,
                bottom: vPadding,
              ),
              child: Row(
                children: <Widget>[
                  if (action.inlineActions.isEmpty) ...[
                    Icon(
                      action.icon,
                      size: iconSize,
                      color: iconColor,
                    ),
                    const SizedBox(width: 11.0),
                  ],
                  Expanded(
                    child: Text(
                      action.label,
                      maxLines: action.inlineActions.isEmpty ? 1 : null,
                      overflow: action.inlineActions.isEmpty
                          ? TextOverflow.ellipsis : TextOverflow.visible,
                      style: ThemeTypography.bodyStyle(
                        color: textColor,
                        fontSize: fontSize,
                        height: dense ? 1.2 : 1.25,
                        fontWeight: compact ? FontWeight.w400 : FontWeight.w500,
                      ),
                    ),
                  ),
                  if (action.trailingBadge != null &&
                      action.trailingBadge!.trim().isNotEmpty) ...<Widget>[
                    const SizedBox(width: 6.0),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 88.0),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6.0,
                          vertical: 2.0,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999.0),
                          color: glass.badgeFillColor,
                        ),
                        child: Text(
                          action.trailingBadge!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.monoMetaStyle(
                            color: glass.badgeTextColor,
                            fontSize: 10.0,
                            letterSpacing: 0.4,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (action.inlineActions.isEmpty) return mainAction;
    return Row(
      children: [
        Expanded(child: mainAction),
        for (final inline in action.inlineActions)
          Tooltip(
            message: inline.semanticLabel ?? inline.label,
            child: Semantics(
              button: true,
              label: inline.semanticLabel ?? inline.label,
              child: InkWell(
                key: inline.key,
                onTap: () => onInlinePressed(inline),
                borderRadius: BorderRadius.circular(13),
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Icon(inline.icon, size: 18, color: glass.iconColor),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _LiquidQuickTileButton extends StatelessWidget {
  const _LiquidQuickTileButton({
    required this.action,
    required this.glass,
    required this.onPressed,
  });

  final LiquidPulloutMenuAction action;
  final AdaptiveLiquidGlassStyle glass;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final Color fgColor = action.isDestructive
        ? glass.dangerColor
        : (action.accentTint ? glass.accentColor : glass.iconColor);
    final Color splashColor = action.isDestructive
        ? glass.destructiveSplashColor
        : glass.splashColor;
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: action.semanticLabel ?? action.label,
      child: InkWell(
        key: action.key,
        onTap: onPressed,
        borderRadius: BorderRadius.circular(12.0),
        splashColor: splashColor,
        highlightColor: splashColor,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44.0, minHeight: 44.0),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2.0, vertical: 3.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(action.icon, size: 17.0, color: fgColor),
                const SizedBox(height: 2.0),
                Text(
                  action.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: ThemeTypography.metaStyle(
                    color: glass.textPrimary,
                    fontSize: 10.2,
                    height: 1.15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LiquidSplitBottomButton extends StatelessWidget {
  const _LiquidSplitBottomButton({
    required this.action,
    required this.glass,
    required this.onPressed,
  });

  final LiquidPulloutMenuAction action;
  final AdaptiveLiquidGlassStyle glass;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final Color textColor = action.isDestructive
        ? glass.dangerColor
        : glass.textPrimary;
    final Color iconColor = action.isDestructive
        ? glass.dangerColor
        : (action.accentTint ? glass.accentColor : glass.iconColor);
    final Color splashColor = action.isDestructive
        ? glass.destructiveSplashColor
        : glass.splashColor;
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: action.semanticLabel ?? action.label,
      child: InkWell(
        key: action.key,
        onTap: onPressed,
        borderRadius: BorderRadius.circular(12.0),
        splashColor: splashColor,
        highlightColor: splashColor,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44.0, minHeight: 44.0),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 5.0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(action.icon, size: 15.5, color: iconColor),
                const SizedBox(width: 4.0),
                Flexible(
                  child: Text(
                    action.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.bodyStyle(
                      color: textColor,
                      fontSize: 12.2,
                      height: 1.18,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _UnifiedLiquidPathClipper extends CustomClipper<Path> {
  const _UnifiedLiquidPathClipper(this.path);

  final Path path;

  @override
  Path getClip(Size size) => path;

  @override
  bool shouldReclip(covariant _UnifiedLiquidPathClipper oldClipper) {
    return oldClipper.path != path;
  }
}

class _LiquidPulloutShadowPainter extends CustomPainter {
  const _LiquidPulloutShadowPainter({
    required this.path,
    required this.theme,
    required this.useDarkGlass,
    required this.intensity,
  });

  final Path path;
  final AdaptivePhotoTheme theme;
  final bool useDarkGlass;
  final double intensity;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || intensity <= 0.01 || theme.shadowStrength <= 0.01) {
      return;
    }
    final Color ink = theme.pack.opticalShadowInk;
    final double strength = (theme.shadowStrength * intensity).clamp(0.0, 1.4);

    // 零 MaskFilter.blur 的多层轻量柔光扩散影（120Hz GPU 零高斯模糊开销，兼顾层次纵深）
    final double outerAlpha = ((useDarkGlass ? 0.095 : 0.042) * strength)
        .clamp(0.0, 0.18);
    final double midAlpha = ((useDarkGlass ? 0.145 : 0.068) * strength)
        .clamp(0.0, 0.26);
    final double contactAlpha = ((useDarkGlass ? 0.21 : 0.095) * strength)
        .clamp(0.0, 0.36);

    final Paint shadowStroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    canvas.save();
    canvas.translate(0.0, 8.0);
    shadowStroke
      ..strokeWidth = 14.0
      ..color = ink.withValues(alpha: outerAlpha);
    canvas.drawPath(path, shadowStroke);
    canvas.restore();

    canvas.save();
    canvas.translate(0.0, 4.5);
    shadowStroke
      ..strokeWidth = 7.0
      ..color = ink.withValues(alpha: midAlpha);
    canvas.drawPath(path, shadowStroke);
    canvas.restore();

    canvas.save();
    canvas.translate(0.0, 2.0);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.fill
        ..isAntiAlias = true
        ..color = ink.withValues(alpha: contactAlpha),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _LiquidPulloutShadowPainter oldDelegate) {
    return oldDelegate.path != path ||
        oldDelegate.theme != theme ||
        oldDelegate.useDarkGlass != useDarkGlass ||
        oldDelegate.intensity != intensity;
  }
}

class _LiquidPulloutBorderPainter extends CustomPainter {
  const _LiquidPulloutBorderPainter({
    required this.path,
    required this.glass,
    required this.intensity,
  });

  final Path path;
  final AdaptiveLiquidGlassStyle glass;
  final double intensity;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || intensity <= 0.01) return;
    final Rect bounds = path.getBounds();
    final Paint strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85
      ..isAntiAlias = true
      ..shader = ui.Gradient.linear(
        bounds.topCenter,
        bounds.bottomCenter,
        <Color>[
          glass.topSpecularColor.withValues(
            alpha: (glass.topSpecularColor.a * intensity).clamp(0.0, 1.0),
          ),
          glass.borderColor.withValues(
            alpha: (glass.borderColor.a * intensity).clamp(0.0, 1.0),
          ),
        ],
      );
    canvas.drawPath(path, strokePaint);
  }

  @override
  bool shouldRepaint(covariant _LiquidPulloutBorderPainter oldDelegate) {
    return oldDelegate.path != path ||
        oldDelegate.glass != glass ||
        oldDelegate.intensity != intensity;
  }
}

/// 基于 [SpringSimulation] 的柔和液态拉展弹簧曲线（轻微优雅过冲后稳态收束于 1.0）。
class _SpringCurve extends Curve {
  _SpringCurve(SpringDescription description)
      : _simulation = SpringSimulation(description, 0.0, 1.0, 0.0);

  final SpringSimulation _simulation;

  @override
  double transformInternal(double t) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    // 映射到 0.58s 物理时间窗，使终点自然贴合 1.0。
    return _simulation.x(t * 0.58).clamp(0.0, 1.05);
  }
}

/// 关闭吸回物理曲线：t 从 1.0 递减至 0.0 时先做极轻蓄力再沿锚点快速收束归零。
class _SuctionReverseCurve extends Curve {
  const _SuctionReverseCurve();

  @override
  double transformInternal(double t) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    final double u = 1.0 - t;
    // 前段极轻蓄力感，后段顺滑三次方加速吸入圆钮。
    final double eased = 1.0 - u * u * (2.65 - 1.65 * u);
    return eased.clamp(0.0, 1.02);
  }
}
