import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import 'clock_album_models.dart';

/// 基于端侧 AI 人脸焦点（`PhotoItem.focusX/focusY ∈ [-1.0, 1.0]`）的
/// 纯逻辑智能避脸落位与 OLED 整分防烧屏漂移引擎。
class ClockFaceAvoidance {
  const ClockFaceAvoidance._();

  /// 防烧屏微移最大单轴偏移上限（单位：dp），覆盖大号数字笔画中心。
  static const double maxBurnInShiftDp = 12.0;

  /// 上/下避让临界区迟滞半宽（抑制连拍人像在 `fy = -0.15` 附近的 0.92 屏高悬崖跳变）。
  static const double _verticalHysteresis = 0.06;
  static const double _verticalSplitY = -0.15;

  /// 启用实质裁剪反解的最小宽高比差阈值（避免近等比画面因微小误差误入伪裁剪分支）。
  static const double _cropAspectThreshold = 0.08;

  /// 根据表盘款式、是否开启自动避脸及当前照片人脸焦点，解析时钟落位、
  /// 照片对齐锚点与动态上下渐隐暗角透明度。
  ///
  /// - 当同时传入有效 [viewportAspectRatio] 与 [imageAspectRatio] 时，
  ///   按 `BoxFit.cover` 精确裁剪投影正/反解照片对齐锚点与时钟避让区，
  ///   彻底避免竖图放横屏切头、表盘 5 压脸及横图放竖屏水平裁人；
  /// - 缺省未传入宽高比时保持向后兼容的经典行为；
  /// - 可选传入 [previousClockAlignment] 在 `fy = -0.15` 边界启用 `±0.06` 迟滞防抖。
  static ClockAvoidancePlan resolve({
    required ClockFaceStyle faceStyle,
    required bool avoidFaceEnabled,
    required PhotoItem? photo,
    double? viewportAspectRatio,
    double? imageAspectRatio,
    Alignment? previousClockAlignment,
  }) {
    final bool isBottomCapsuleFace = faceStyle == ClockFaceStyle.liquidWhisper;

    // 规则 1：用户关闭「自动避脸」（选「居中」）
    if (!avoidFaceEnabled) {
      if (isBottomCapsuleFace) {
        return const ClockAvoidancePlan(
          clockAlignment: Alignment(0.0, 0.78),
          photoAlignment: Alignment.center,
          topScrimAlpha: 0.12,
          bottomScrimAlpha: 0.42,
          isFaceAvoided: false,
        );
      }
      return const ClockAvoidancePlan(
        clockAlignment: Alignment(0.0, -0.06),
        photoAlignment: Alignment.center,
        topScrimAlpha: 0.24,
        bottomScrimAlpha: 0.26,
        isFaceAvoided: false,
      );
    }

    final bool hasValidFace =
        photo != null &&
        photo.hasFaceFocus &&
        photo.focusX!.isFinite &&
        photo.focusY!.isFinite;

    final bool hasAspectRatios =
        viewportAspectRatio != null &&
        imageAspectRatio != null &&
        viewportAspectRatio.isFinite &&
        imageAspectRatio.isFinite &&
        viewportAspectRatio > 0.0 &&
        imageAspectRatio > 0.0;

    if (hasAspectRatios) {
      return _resolveWithCoverProjection(
        isBottomCapsuleFace: isBottomCapsuleFace,
        hasValidFace: hasValidFace,
        photo: photo,
        viewportAspectRatio: viewportAspectRatio,
        imageAspectRatio: imageAspectRatio,
        previousClockAlignment: previousClockAlignment,
      );
    }

    // 规则 5（缺省宽高比兼容模式）：表盘 5 固定落于底部安全区
    if (isBottomCapsuleFace) {
      if (hasValidFace) {
        final double fx = photo.focusX!.clamp(-1.0, 1.0).toDouble();
        final double fy = photo.focusY!.clamp(-1.0, 1.0).toDouble();
        if (fy > 0.28) {
          return ClockAvoidancePlan(
            clockAlignment: const Alignment(0.0, 0.78),
            photoAlignment: Alignment((fx * 0.4).clamp(-1.0, 1.0), 0.35),
            topScrimAlpha: 0.10,
            bottomScrimAlpha: 0.46,
            isFaceAvoided: true,
          );
        }
      }
      return const ClockAvoidancePlan(
        clockAlignment: Alignment(0.0, 0.78),
        photoAlignment: Alignment.center,
        topScrimAlpha: 0.12,
        bottomScrimAlpha: 0.44,
        isFaceAvoided: false,
      );
    }

    // 规则 2：表盘 1～4 无明显人脸或纯风景照 -> 黄金视觉中上部
    if (!hasValidFace) {
      return const ClockAvoidancePlan(
        clockAlignment: Alignment(0.0, -0.14),
        photoAlignment: Alignment.center,
        topScrimAlpha: 0.30,
        bottomScrimAlpha: 0.20,
        isFaceAvoided: false,
      );
    }

    final double fx = photo.focusX!.clamp(-1.0, 1.0).toDouble();
    final double fy = photo.focusY!.clamp(-1.0, 1.0).toDouble();

    // 规则 3a：人物偏中下（focusY >= 0.05）-> 时钟上移至上部安全区，顶部暗角加强
    if (fy >= 0.05) {
      return const ClockAvoidancePlan(
        clockAlignment: Alignment(0.0, -0.46),
        photoAlignment: Alignment.center,
        topScrimAlpha: 0.46,
        bottomScrimAlpha: 0.14,
        isFaceAvoided: true,
      );
    }

    // 规则 3b：人物偏中上（带 ±0.06 迟滞防悬崖跳变）-> 时钟下移至下部安全区
    if (_shouldPreferBottomClock(fy, previousClockAlignment)) {
      return const ClockAvoidancePlan(
        clockAlignment: Alignment(0.0, 0.44),
        photoAlignment: Alignment.center,
        topScrimAlpha: 0.14,
        bottomScrimAlpha: 0.48,
        isFaceAvoided: true,
      );
    }

    // 规则 4：人物恰好居中（-0.15 < focusY < 0.05）-> 照片微推下方 + 时钟落于上部安全区双向避让
    return ClockAvoidancePlan(
      clockAlignment: const Alignment(0.0, -0.48),
      photoAlignment: Alignment((fx * 0.4).clamp(-1.0, 1.0), -0.45),
      topScrimAlpha: 0.48,
      bottomScrimAlpha: 0.14,
      isFaceAvoided: true,
    );
  }

  /// 基于 `BoxFit.cover` 几何正/反解的精准避脸模型。
  static ClockAvoidancePlan _resolveWithCoverProjection({
    required bool isBottomCapsuleFace,
    required bool hasValidFace,
    required PhotoItem? photo,
    required double viewportAspectRatio,
    required double imageAspectRatio,
    required Alignment? previousClockAlignment,
  }) {
    if (!hasValidFace || photo == null) {
      if (isBottomCapsuleFace) {
        return const ClockAvoidancePlan(
          clockAlignment: Alignment(0.0, 0.78),
          photoAlignment: Alignment.center,
          topScrimAlpha: 0.12,
          bottomScrimAlpha: 0.44,
          isFaceAvoided: false,
        );
      }
      return const ClockAvoidancePlan(
        clockAlignment: Alignment(0.0, -0.14),
        photoAlignment: Alignment.center,
        topScrimAlpha: 0.30,
        bottomScrimAlpha: 0.20,
        isFaceAvoided: false,
      );
    }

    final double fx = photo.focusX!.clamp(-1.0, 1.0).toDouble();
    final double fy = photo.focusY!.clamp(-1.0, 1.0).toDouble();

    // 水平裁剪反解（Rs > Rd + 0.08 时将 X_screen 严格约束在 [-0.65, 0.65] 绝不裁人）
    final double solvedAx = _solveHorizontalAlignment(
      fx: fx,
      imageAspectRatio: imageAspectRatio,
      viewportAspectRatio: viewportAspectRatio,
    );
    final bool hasVerticalCrop =
        imageAspectRatio < viewportAspectRatio - _cropAspectThreshold;

    // 场景 A：竖图放横屏（Rs < Rd，存在垂直裁剪余量 1 - rhoY > 0）
    if (hasVerticalCrop) {
      final double rhoY = (imageAspectRatio / viewportAspectRatio).clamp(
        1e-4,
        1.0,
      );

      // 表盘 5（底部胶囊）：统一反解 ay 将人像送入上方安全区 Y_target = -0.15，
      // 既绝不切掉偏上人头，也彻底远离底部 y = 0.78 胶囊。
      if (isBottomCapsuleFace) {
        final double ay = _solveVerticalAlignment(
          fy: fy,
          rhoY: rhoY,
          targetScreenY: -0.15,
        );
        final bool shifted = ay.abs() > 0.02 || solvedAx.abs() > 0.02;
        return ClockAvoidancePlan(
          clockAlignment: const Alignment(0.0, 0.78),
          photoAlignment: Alignment(solvedAx, ay),
          topScrimAlpha: 0.10,
          bottomScrimAlpha: 0.46,
          isFaceAvoided: shifted,
        );
      }

      // 表盘 1～4：分别求解「人像落下半屏（时钟在上）」与「人像落上半屏（时钟在下）」两个候选落位，
      // 优先保人像完整绝不切头并与表盘形成安全上下避让，同时结合 ±0.06 迟滞抑制跳变。
      final double ayForClockTop = _solveVerticalAlignment(
        fy: fy,
        rhoY: rhoY,
        targetScreenY: 0.35,
      );
      final double faceYWhenClockTop = _projectCoordinate(
        coord: fy,
        alignment: ayForClockTop,
        visibleRatio: rhoY,
      );

      final double ayForClockBottom = _solveVerticalAlignment(
        fy: fy,
        rhoY: rhoY,
        targetScreenY: -0.35,
      );
      final double faceYWhenClockBottom = _projectCoordinate(
        coord: fy,
        alignment: ayForClockBottom,
        visibleRatio: rhoY,
      );

      // 校验候选方案是否能把人像完整保留在屏幕内且留出避让区
      final bool clockTopSafe =
          faceYWhenClockTop >= 0.12 && faceYWhenClockTop <= 0.78;
      final bool clockBottomSafe =
          faceYWhenClockBottom <= -0.12 && faceYWhenClockBottom >= -0.78;

      final bool placeClockAtBottom;
      final bool useHighTopSafetyZone;
      if (clockTopSafe && !clockBottomSafe) {
        placeClockAtBottom = false;
        useHighTopSafetyZone = false;
      } else if (clockBottomSafe && !clockTopSafe) {
        placeClockAtBottom = true;
        useHighTopSafetyZone = false;
      } else if (!clockTopSafe && !clockBottomSafe) {
        // 裁剪余量受限的居中人脸（|fy| < 0.15）不再用 fy < 0.0 绕过迟滞制造 1.14 屏高跳变：
        // 未受底部迟滞保持时直接进高位安全区 -0.68；仅当 fy <= -0.15 或迟滞判定留底时才放安全低位。
        final bool preferBottom = _shouldPreferBottomClock(
          fy,
          previousClockAlignment,
        );
        if (fy.abs() < 0.15 && !preferBottom) {
          placeClockAtBottom = false;
          useHighTopSafetyZone = true;
        } else {
          placeClockAtBottom = fy <= -0.15 || preferBottom;
          useHighTopSafetyZone = false;
        }
      } else {
        // 双侧均安全：按 fy + ±0.06 迟滞决定时钟在上方还是下方
        placeClockAtBottom = _shouldPreferBottomClock(
          fy,
          previousClockAlignment,
        );
        useHighTopSafetyZone = false;
      }

      if (placeClockAtBottom) {
        final double clockY = faceYWhenClockBottom > -0.25
            ? 0.68
            : (faceYWhenClockBottom > -0.32 ? 0.56 : 0.44);
        return ClockAvoidancePlan(
          clockAlignment: Alignment(0.0, clockY),
          photoAlignment: Alignment(solvedAx, ayForClockBottom),
          topScrimAlpha: 0.14,
          bottomScrimAlpha: 0.48,
          isFaceAvoided: true,
        );
      }

      final double clockY = useHighTopSafetyZone
          ? -0.68
          : (faceYWhenClockTop < 0.22 ? -0.58 : -0.46);
      return ClockAvoidancePlan(
        clockAlignment: Alignment(0.0, clockY),
        photoAlignment: Alignment(solvedAx, ayForClockTop),
        topScrimAlpha: useHighTopSafetyZone ? 0.50 : 0.46,
        bottomScrimAlpha: 0.14,
        isFaceAvoided: true,
      );
    }

    // 场景 B：横图放横屏或横图放竖屏（Rs >= Rd - 0.08，无实质垂直裁剪余量，Y_screen ≈ fy）
    if (isBottomCapsuleFace) {
      final bool horizontallyAdjusted = solvedAx.abs() > 0.02;
      return ClockAvoidancePlan(
        clockAlignment: const Alignment(0.0, 0.78),
        photoAlignment: Alignment(solvedAx, 0.0),
        topScrimAlpha: 0.12,
        bottomScrimAlpha: 0.44,
        isFaceAvoided: horizontallyAdjusted,
      );
    }

    // 表盘 1～4 · 横图：人偏上（含 ±0.06 迟滞）-> 时钟落下方安全区
    if (_shouldPreferBottomClock(fy, previousClockAlignment)) {
      final double bottomClockY = fy > -0.25 ? 0.68 : 0.56;
      return ClockAvoidancePlan(
        clockAlignment: Alignment(0.0, bottomClockY),
        photoAlignment: Alignment(solvedAx, 0.0),
        topScrimAlpha: 0.14,
        bottomScrimAlpha: 0.48,
        isFaceAvoided: true,
      );
    }

    // 表盘 1～4 · 横图：人偏中下（fy >= 0.05）-> 时钟落上方安全区
    if (fy >= 0.05) {
      final double clockY = fy < 0.18 ? -0.60 : -0.46;
      return ClockAvoidancePlan(
        clockAlignment: Alignment(0.0, clockY),
        photoAlignment: Alignment(solvedAx, 0.0),
        topScrimAlpha: 0.46,
        bottomScrimAlpha: 0.14,
        isFaceAvoided: true,
      );
    }

    // 表盘 1～4 · 横图：人脸居中（-0.15 < fy < 0.05）且垂直无法推图 ->
    // 将表盘推至更高安全区（-0.68），彻底避免表盘底缘压住 [-0.15, +0.05] 人脸。
    return ClockAvoidancePlan(
      clockAlignment: const Alignment(0.0, -0.68),
      photoAlignment: Alignment(solvedAx, 0.0),
      topScrimAlpha: 0.50,
      bottomScrimAlpha: 0.14,
      isFaceAvoided: true,
    );
  }

  /// 带 `±0.06` 迟滞的上下分界判定：抑制连拍人像在 `fy = -0.15` 处 0.92 屏高跳变。
  static bool _shouldPreferBottomClock(
    double fy,
    Alignment? previousClockAlignment,
  ) {
    if (previousClockAlignment != null) {
      if (previousClockAlignment.y > 0.10) {
        return fy <= _verticalSplitY + _verticalHysteresis;
      }
      if (previousClockAlignment.y < -0.10) {
        return fy <= _verticalSplitY - _verticalHysteresis;
      }
    }
    return fy <= _verticalSplitY;
  }

  /// 横图放竖屏（Rs > Rd + 0.08）水平反解：使屏幕水平投影落于 `[-0.65, 0.65]` 绝不水平裁人。
  static double _solveHorizontalAlignment({
    required double fx,
    required double imageAspectRatio,
    required double viewportAspectRatio,
  }) {
    if (imageAspectRatio <= viewportAspectRatio + _cropAspectThreshold) {
      return 0.0;
    }
    final double rhoX = (viewportAspectRatio / imageAspectRatio).clamp(
      1e-4,
      1.0,
    );
    final double slackX = 1.0 - rhoX;
    if (slackX <= 1e-4) return 0.0;
    final double targetScreenX = (fx * 0.55).clamp(-0.65, 0.65);
    return ((fx - rhoX * targetScreenX) / slackX).clamp(-1.0, 1.0).toDouble();
  }

  /// 竖图放横屏（Rs < Rd）垂直反解：`ay = clamp((fy - rhoY * targetY) / (1 - rhoY), -1, 1)`。
  static double _solveVerticalAlignment({
    required double fy,
    required double rhoY,
    required double targetScreenY,
  }) {
    final double slackY = 1.0 - rhoY;
    if (slackY <= 1e-4) return 0.0;
    return ((fy - rhoY * targetScreenY) / slackY).clamp(-1.0, 1.0).toDouble();
  }

  /// `BoxFit.cover` 单轴正投影：原图归一化坐标 -> 屏幕归一化坐标。
  static double _projectCoordinate({
    required double coord,
    required double alignment,
    required double visibleRatio,
  }) {
    return (coord - alignment * (1.0 - visibleRatio)) / visibleRatio;
  }

  /// OLED 整分防烧屏双频低步长非闭合漂移轨迹。
  ///
  /// - 采用 4 组互质长周期（197 / 313 / 251 / 389 分钟）双频叠加，完整周期超万年，
  ///   杜绝短周期闭环导致的笔画中心像素长期持续点亮；
  /// - 单轴覆盖 `±10~11.4dp`（严格 `<= maxBurnInShiftDp (12.0dp)`），真正移出大字笔画中心；
  /// - 相邻整分钟最大欧氏步进约 `0.42dp`（严格 `<= 0.6dp`），单帧直跳肉眼完全无感。
  static Offset burnInOffsetForMinute(int totalMinutes) {
    const double twoPi = 2.0 * math.pi;
    final double tX1 = (totalMinutes % 197) * (twoPi / 197.0);
    final double tX2 = (totalMinutes % 313) * (twoPi / 313.0);
    final double tY1 = (totalMinutes % 251) * (twoPi / 251.0);
    final double tY2 = (totalMinutes % 389) * (twoPi / 389.0);

    final double dx = (math.sin(tX1) * 8.4 + math.cos(tX2) * 3.0)
        .clamp(-maxBurnInShiftDp, maxBurnInShiftDp)
        .toDouble();
    final double dy =
        (math.sin(tY1 + math.pi / 4.0) * 8.2 +
                math.sin(tY2 + math.pi / 3.0) * 3.0)
            .clamp(-maxBurnInShiftDp, maxBurnInShiftDp)
            .toDouble();
    return Offset(dx, dy);
  }
}
