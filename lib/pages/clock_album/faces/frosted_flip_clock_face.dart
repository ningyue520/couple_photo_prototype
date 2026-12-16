import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../theme/theme_typography.dart';
import '../clock_album_models.dart';
import '../system_second_clock_controller.dart';

/// 表盘 1：磨砂液态玻璃机械翻页大钟（`HH : MM` 大牌 + 齐底主题强调色 `SS` 翻页小牌）。
///
/// 性能与防挂死保障：
/// - 主 3 枚翻页牌统一使用 `BackdropFilter.grouped` + 静态 `ImageFilter.blur` 常量共享背景采样，
///   上下 2 枚辅助信息胶囊采用高定半透深玻璃渐变+1px 描边去模糊，常驻模糊由 5 路降至 3 路；
/// - 秒牌/分牌/时牌的数值监听下沉至 [_GlassFlipTile] 内部叶片层 [RepaintBoundary]，
///   每秒跳变时牌底阴影、磨砂玻璃、切割缝、铰链、角标与外框 **0 次 rebuild**；
/// - 3D 翻页期间缓存复用静态上下半片子树并去除内部 `FittedBox`，消除每帧重复文字测量；
/// - `reduceMotion` 开启时直接静态瞬切（0 补间、0 `OpacityLayer`、1Hz 单帧刷新）。
class FrostedFlipClockFace extends StatelessWidget {
  const FrostedFlipClockFace({
    super.key,
    required this.controller,
    required this.displayContext,
  });

  final SystemSecondClockController controller;
  final ClockPhotoDisplayContext displayContext;

  static const Color _roseHeart = Color(0xFFF0A8B8);

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final double contentOpacity = displayContext.clockContentOpacity;
    final ClockThemePalette palette = displayContext.effectivePalette;
    final Color primaryInk = palette.textPrimary.withValues(
      alpha: 0.97 * contentOpacity,
    );
    final Color secondaryInk = palette.textSecondary.withValues(
      alpha: 0.92 * contentOpacity,
    );
    final Color accentInk = palette.accentInk.withValues(
      alpha: 0.96 * contentOpacity,
    );
    final Color heartInk =
        (Color.lerp(palette.accentInk, _roseHeart, 0.45) ?? _roseHeart)
            .withValues(alpha: 0.92 * contentOpacity);

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double availW = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : screenSize.width;
          final double availH = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : screenSize.height;

          // 基准内容区约 604 × 336dp，预留避脸定位与屏幕边缘安全留白。
          final double baseWidth = displayContext.showSeconds ? 604.0 : 464.0;
          const double baseHeight = 336.0;
          final double fitW = ((availW - 32.0).clamp(240.0, 2400.0)) / baseWidth;
          final double fitH = ((availH - 24.0).clamp(180.0, 1600.0)) / baseHeight;
          final double visualTarget = math.min(
            availW / 960.0,
            availH / 620.0,
          );
          final double scale = math
              .min(math.min(fitW, fitH), visualTarget.clamp(0.54, 1.14))
              .clamp(0.46, 1.14);

          final double bigW = 208.0 * scale;
          final double bigH = 226.0 * scale;
          final double bigFont = 118.0 * scale;
          final double bigRadius = 25.0 * scale;

          final double secW = 116.0 * scale;
          final double secH = 130.0 * scale;
          final double secFont = 64.0 * scale;
          final double secRadius = 19.0 * scale;

          final double colonGapW = 34.0 * scale;
          final double secGapW = 20.0 * scale;
          final double verticalGap = 16.0 * scale;
          final double dateFontSize = (13.5 * scale).clamp(9.5, 16.0);
          final double footerFontSize = (13.0 * scale).clamp(9.5, 15.5);

          final _FlipFooterInfo? footerInfo = _resolveFooterInfo(displayContext);

          return Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 16.0 * scale,
              vertical: 8.0 * scale,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                // 顶部日期高定半透深玻璃胶囊（去模糊降 GPU 路数）
                RepaintBoundary(
                  child: ValueListenableBuilder<ClockDateSnapshot>(
                    valueListenable: controller.dateSnapshotNotifier,
                    builder: (BuildContext context, ClockDateSnapshot snap, _) {
                      return _GlassInfoPill(
                        scale: scale,
                        maxWidth: math.min(
                          520.0 * scale,
                          math.max(200.0, availW - 36.0),
                        ),
                        contentOpacity: contentOpacity,
                        palette: palette,
                        child: Text(
                          displayContext.withAnniversary(snap.fullMetaLine),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.numeralStyle(
                            color: primaryInk.withValues(
                              alpha: 0.94 * contentOpacity,
                            ),
                            fontSize: dateFontSize,
                            fontWeight: FontWeight.w400,
                            letterSpacing: 0.65 * scale,
                            height: 1.2,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                SizedBox(height: verticalGap),
                // 主翻页牌行：HH : MM（单一当前时间语义节点）+ 齐底精巧 SS（独立单一秒数语义节点）
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: <Widget>[
                      ValueListenableBuilder<int>(
                        valueListenable: controller.hourMinuteNotifier,
                        builder:
                            (BuildContext context, int hourMinute, Widget? child) {
                              final int normalized = hourMinute.clamp(0, 1439);
                              final String hh = (normalized ~/ 60)
                                  .toString()
                                  .padLeft(2, '0');
                              final String mm = (normalized % 60)
                                  .toString()
                                  .padLeft(2, '0');
                              return Semantics(
                                label: '当前时间 $hh:$mm',
                                excludeSemantics: true,
                                child: child,
                              );
                            },
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: <Widget>[
                            // 小时大牌（左上轻印 AM/PM，仅叶片层与角标订阅 hourNotifier）
                            RepaintBoundary(
                              child: _GlassFlipTile(
                                valueListenable: controller.hourNotifier,
                                width: bigW,
                                height: bigH,
                                borderRadius: bigRadius,
                                fontSize: bigFont,
                                textColor: primaryInk,
                                scale: scale,
                                contentOpacity: contentOpacity,
                                reduceMotion: displayContext.reduceMotion,
                                palette: palette,
                                cornerBadgeBuilder: (int hour) =>
                                    hour >= 12 ? 'PM' : 'AM',
                                cornerBadgeAlignment: Alignment.topLeft,
                                cornerBadgeColor: palette.textSecondary
                                    .withValues(alpha: 0.84 * contentOpacity),
                                isCompact: false,
                              ),
                            ),
                            // 柔和双点冒号（垂直居中于大牌高度）
                            SizedBox(
                              width: colonGapW,
                              height: bigH,
                              child: Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    _SoftColonDot(
                                      diameter: 9.5 * scale,
                                      color: palette.textPrimary.withValues(
                                        alpha: 0.78 * contentOpacity,
                                      ),
                                    ),
                                    SizedBox(height: 28.0 * scale),
                                    _SoftColonDot(
                                      diameter: 9.5 * scale,
                                      color: palette.textPrimary.withValues(
                                        alpha: 0.78 * contentOpacity,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            // 分钟大牌
                            RepaintBoundary(
                              child: _GlassFlipTile(
                                valueListenable: controller.minuteNotifier,
                                width: bigW,
                                height: bigH,
                                borderRadius: bigRadius,
                                fontSize: bigFont,
                                textColor: primaryInk,
                                scale: scale,
                                contentOpacity: contentOpacity,
                                reduceMotion: displayContext.reduceMotion,
                                palette: palette,
                                isCompact: false,
                              ),
                            ),
                          ],
                        ),
                      ),
                      // 齐底精巧秒牌（关闭秒数时平滑隐去，且彻底不挂载 clock_seconds_display 节点；
                      // reduceMotion 下不挂载 AnimatedSize，避免 Duration.zero 布局重入崩溃）
                      _buildOptionalAnimatedSize(
                        reduceMotion: displayContext.reduceMotion,
                        duration: const Duration(milliseconds: 240),
                        alignment: Alignment.bottomLeft,
                        child: displayContext.showSeconds
                            ? Padding(
                                padding: EdgeInsets.only(left: secGapW),
                                child: RepaintBoundary(
                                  key: const Key('clock_seconds_display'),
                                  child: ValueListenableBuilder<int>(
                                    valueListenable: controller.secondNotifier,
                                    builder:
                                        (
                                          BuildContext context,
                                          int sec,
                                          Widget? child,
                                        ) {
                                          final int clampedSec = sec.clamp(
                                            0,
                                            59,
                                          );
                                          return Semantics(
                                            label: '$clampedSec 秒',
                                            excludeSemantics: true,
                                            child: child,
                                          );
                                        },
                                    child: _GlassFlipTile(
                                      valueListenable:
                                          controller.secondNotifier,
                                      width: secW,
                                      height: secH,
                                      borderRadius: secRadius,
                                      fontSize: secFont,
                                      textColor: accentInk,
                                      scale: scale,
                                      contentOpacity: contentOpacity,
                                      reduceMotion: displayContext.reduceMotion,
                                      palette: palette,
                                      staticCornerBadgeText: 'SEC',
                                      cornerBadgeAlignment: Alignment.topRight,
                                      cornerBadgeColor: palette.accentInk
                                          .withValues(
                                            alpha: 0.84 * contentOpacity,
                                          ),
                                      isCompact: true,
                                    ),
                                  ),
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ),
                ),
                // 下方高定半透深玻璃情感胶囊（单一 Text.rich 杜绝 1:1 等权截断浪费）
                if (footerInfo != null) ...<Widget>[
                  SizedBox(height: verticalGap),
                  RepaintBoundary(
                    child: _GlassInfoPill(
                      scale: scale,
                      maxWidth: math.min(
                        520.0 * scale,
                        math.max(200.0, availW - 36.0),
                      ),
                      contentOpacity: contentOpacity,
                      palette: palette,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (footerInfo.showHeart) ...<Widget>[
                            Icon(
                              Icons.favorite_rounded,
                              size: (13.0 * scale).clamp(10.0, 16.0),
                              color: heartInk,
                            ),
                            SizedBox(width: 6.0 * scale),
                          ],
                          Flexible(
                            child: Text.rich(
                              TextSpan(
                                children: <InlineSpan>[
                                  TextSpan(
                                    text: footerInfo.primaryText,
                                    style: ThemeTypography.editorialCaptionStyle(
                                      color: primaryInk.withValues(
                                        alpha: 0.94 * contentOpacity,
                                      ),
                                      fontSize: footerFontSize,
                                      fontWeight: FontWeight.w400,
                                      letterSpacing: 0.35 * scale,
                                      height: 1.2,
                                    ),
                                  ),
                                  if (footerInfo.secondaryText != null) ...<
                                    InlineSpan
                                  >[
                                    TextSpan(
                                      text: '  |  ',
                                      style:
                                          ThemeTypography.editorialCaptionStyle(
                                            color: secondaryInk.withValues(
                                              alpha: 0.42 * contentOpacity,
                                            ),
                                            fontSize: footerFontSize,
                                            fontWeight: FontWeight.w400,
                                            height: 1.2,
                                          ),
                                    ),
                                    TextSpan(
                                      text: footerInfo.secondaryText!,
                                      style:
                                          ThemeTypography.editorialCaptionStyle(
                                            color: secondaryInk,
                                            fontSize: footerFontSize,
                                            fontWeight: FontWeight.w400,
                                            letterSpacing: 0.35 * scale,
                                            height: 1.2,
                                          ),
                                    ),
                                  ],
                                ],
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  static Widget _buildOptionalAnimatedSize({
    required bool reduceMotion,
    required Duration duration,
    AlignmentGeometry alignment = Alignment.center,
    required Widget child,
  }) {
    if (reduceMotion) return child;
    return AnimatedSize(
      duration: duration,
      curve: Curves.easeOutCubic,
      alignment: alignment,
      child: child,
    );
  }

  static _FlipFooterInfo? _resolveFooterInfo(ClockPhotoDisplayContext ctx) {
    final int? days = ctx.togetherDays;
    final String? daysLabel = (days != null && days > 0)
        ? (ctx.isCouplePaired ? '相伴 $days 天' : '记录 $days 天')
        : null;
    final String? anniversary = ctx.anniversaryCountdownLabel;
    final String location = ctx.effectiveLocationCaption;

    if (daysLabel != null && anniversary != null) {
      return _FlipFooterInfo(
        showHeart: ctx.isCouplePaired,
        primaryText: daysLabel,
        secondaryText: anniversary,
      );
    }
    if (daysLabel != null) {
      return _FlipFooterInfo(
        showHeart: ctx.isCouplePaired,
        primaryText: daysLabel,
        secondaryText: location.isNotEmpty ? location : null,
      );
    }
    if (anniversary != null) {
      return _FlipFooterInfo(
        showHeart: false,
        primaryText: anniversary,
        secondaryText: location.isNotEmpty ? location : null,
      );
    }
    if (location.isNotEmpty) {
      return _FlipFooterInfo(showHeart: false, primaryText: location);
    }
    return null;
  }
}

class _FlipFooterInfo {
  const _FlipFooterInfo({
    required this.showHeart,
    required this.primaryText,
    this.secondaryText,
  });

  final bool showHeart;
  final String primaryText;
  final String? secondaryText;
}

class _SoftColonDot extends StatelessWidget {
  const _SoftColonDot({required this.diameter, required this.color});

  final double diameter;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: diameter,
      height: diameter,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color,
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: const Color(0xFF000000).withValues(alpha: 0.42),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
    );
  }
}

/// 高定半透深玻璃信息胶囊：去除冗余 `BackdropFilter`，以双段深玻璃渐变 + 1px 透光描边
/// 维持精致质感同时把常驻模糊从 5 路压降至 3 路，并在亮白底照片上保障 WCAG 对比度。
class _GlassInfoPill extends StatelessWidget {
  const _GlassInfoPill({
    required this.scale,
    required this.maxWidth,
    required this.contentOpacity,
    required this.palette,
    required this.child,
  });

  final double scale;
  final double maxWidth;
  final double contentOpacity;
  final ClockThemePalette palette;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(maxWidth: maxWidth),
      padding: EdgeInsets.symmetric(
        horizontal: (18.0 * scale).clamp(11.0, 22.0),
        vertical: (7.5 * scale).clamp(5.0, 10.0),
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999.0),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            palette.glassFillTop.withValues(alpha: 0.68),
            palette.glassFillBottom.withValues(alpha: 0.74),
          ],
        ),
        border: Border.all(
          color: palette.glassBorder.withValues(alpha: 0.28 * contentOpacity),
          width: 1.0,
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: const Color(0xFF000000).withValues(alpha: 0.24),
            blurRadius: 12.0 * scale,
            offset: Offset(0, 4.0 * scale),
          ),
        ],
      ),
      child: child,
    );
  }
}

/// 单枚磨砂液态玻璃 3D 翻页牌：
/// - 静态外壳（阴影、`BackdropFilter.grouped`、切割缝、铰链、固定角标与外框）永不随秒跳变 rebuild；
/// - 数值监听彻底下沉到内部叶片层 [_FlipTileLeafStage] 的独立 [RepaintBoundary] 中。
class _GlassFlipTile extends StatelessWidget {
  const _GlassFlipTile({
    required this.valueListenable,
    required this.width,
    required this.height,
    required this.borderRadius,
    required this.fontSize,
    required this.textColor,
    required this.scale,
    required this.contentOpacity,
    required this.reduceMotion,
    required this.isCompact,
    required this.palette,
    this.staticCornerBadgeText,
    this.cornerBadgeBuilder,
    this.cornerBadgeAlignment = Alignment.topLeft,
    this.cornerBadgeColor,
  });

  static final ImageFilter _tileBlurFilter = ImageFilter.blur(
    sigmaX: 18.0,
    sigmaY: 18.0,
  );

  final ValueListenable<int> valueListenable;
  final double width;
  final double height;
  final double borderRadius;
  final double fontSize;
  final Color textColor;
  final double scale;
  final double contentOpacity;
  final bool reduceMotion;
  final bool isCompact;
  final ClockThemePalette palette;
  final String? staticCornerBadgeText;
  final String Function(int value)? cornerBadgeBuilder;
  final Alignment cornerBadgeAlignment;
  final Color? cornerBadgeColor;

  @override
  Widget build(BuildContext context) {
    final BorderRadius radius = BorderRadius.circular(borderRadius);
    final double hingeWidth = (isCompact ? 2.8 : 3.6) * scale;
    final double hingeHeight = (isCompact ? 13.0 : 20.0) * scale;
    final double hingeInset = (isCompact ? 5.0 : 8.0) * scale;
    final double badgeFontSize = ((isCompact ? 10.0 : 11.5) * scale).clamp(
      9.5,
      14.0,
    );
    final Color effectiveBadgeColor =
        cornerBadgeColor ??
        palette.textSecondary.withValues(alpha: 0.84 * contentOpacity);

    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: const Color(0xFF000000).withValues(alpha: 0.34),
            blurRadius: 24.0 * scale,
            offset: Offset(0, 10.0 * scale),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            // 静态牌底磨砂玻璃：共享 BackdropGroup 单次背景纹理采样，绝不随翻页重模糊
            BackdropFilter.grouped(
              filter: _tileBlurFilter,
              child: const SizedBox.expand(),
            ),
            // 叶片层独立 RepaintBoundary：仅此处监听数值跳变，外壳每秒 0 次 rebuild；
            // 套 ExcludeSemantics 彻底消除上下双半片与 3D 翻页三半片造成的重复读屏节点。
            ExcludeSemantics(
              child: RepaintBoundary(
                child: _FlipTileLeafStage(
                  valueListenable: valueListenable,
                  width: width,
                  height: height,
                  fontSize: fontSize,
                  textColor: textColor,
                  scale: scale,
                  reduceMotion: reduceMotion,
                  palette: palette,
                ),
              ),
            ),
            // 中央 2.5px 机械切割缝 + 微弱底缘反光
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Container(
                    height: 2.5,
                    color: palette.scrimInk.withValues(alpha: 0.78),
                  ),
                  Container(
                    height: 0.6,
                    color: palette.glassBorder.withValues(alpha: 0.14),
                  ),
                ],
              ),
            ),
            // 左右对称金属微铰链
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: EdgeInsets.only(left: hingeInset),
                child: _MetalMicroHinge(width: hingeWidth, height: hingeHeight),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: EdgeInsets.only(right: hingeInset),
                child: _MetalMicroHinge(width: hingeWidth, height: hingeHeight),
              ),
            ),
            // 左上 AM/PM 或右上 SEC 轻印角标（WCAG >= 0.80 不透明度）
            if (staticCornerBadgeText != null)
              _buildCornerBadge(
                text: staticCornerBadgeText!,
                fontSize: badgeFontSize,
                color: effectiveBadgeColor,
              )
            else if (cornerBadgeBuilder != null)
              ValueListenableBuilder<int>(
                valueListenable: valueListenable,
                builder: (BuildContext context, int raw, _) {
                  return _buildCornerBadge(
                    text: cornerBadgeBuilder!(raw),
                    fontSize: badgeFontSize,
                    color: effectiveBadgeColor,
                  );
                },
              ),
            // 外圈 1px 透光描边（置于最顶层保清晰轮廓）
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(
                    color: palette.glassBorder.withValues(
                      alpha: 0.28 * contentOpacity,
                    ),
                    width: 1.0,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCornerBadge({
    required String text,
    required double fontSize,
    required Color color,
  }) {
    return ExcludeSemantics(
      child: Align(
        alignment: cornerBadgeAlignment,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: (isCompact ? 10.0 : 14.0) * scale,
            vertical: (isCompact ? 7.5 : 11.5) * scale,
          ),
          child: Text(
            text,
            maxLines: 1,
            softWrap: false,
            style: ThemeTypography.monoMetaStyle(
              color: color,
              fontSize: fontSize,
              fontWeight: FontWeight.w500,
              letterSpacing: 0.9 * scale,
            ),
          ),
        ),
      ),
    );
  }
}

/// 翻页牌内部叶片层：直接监听 [valueListenable]，并缓存当前/旧值的上下半片静态子树
/// （移除内部每帧 `FittedBox` 测量），260ms 3D 翻页期间零冗余文本排版；
/// `reduceMotion` 下直接瞬切（0 动画、0 `OpacityLayer`）。
class _FlipTileLeafStage extends StatefulWidget {
  const _FlipTileLeafStage({
    required this.valueListenable,
    required this.width,
    required this.height,
    required this.fontSize,
    required this.textColor,
    required this.scale,
    required this.reduceMotion,
    required this.palette,
  });

  final ValueListenable<int> valueListenable;
  final double width;
  final double height;
  final double fontSize;
  final Color textColor;
  final double scale;
  final bool reduceMotion;
  final ClockThemePalette palette;

  @override
  State<_FlipTileLeafStage> createState() => _FlipTileLeafStageState();
}

class _FlipTileLeafStageState extends State<_FlipTileLeafStage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late String _previousValue;
  late String _currentValue;

  late Widget _prevTopLeaf;
  late Widget _prevBottomLeaf;
  late Widget _currTopLeaf;
  late Widget _currBottomLeaf;

  static String _formatTwoDigits(int value) =>
      value.clamp(0, 99).toString().padLeft(2, '0');

  @override
  void initState() {
    super.initState();
    _currentValue = _formatTwoDigits(widget.valueListenable.value);
    _previousValue = _currentValue;
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
    );
    _rebuildLeafCache();
    widget.valueListenable.addListener(_onValueChanged);
  }

  @override
  void didUpdateWidget(covariant _FlipTileLeafStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.valueListenable != widget.valueListenable) {
      oldWidget.valueListenable.removeListener(_onValueChanged);
      widget.valueListenable.addListener(_onValueChanged);
    }

    final bool styleChanged =
        oldWidget.width != widget.width ||
        oldWidget.height != widget.height ||
        oldWidget.fontSize != widget.fontSize ||
        oldWidget.textColor != widget.textColor ||
        oldWidget.scale != widget.scale ||
        oldWidget.palette != widget.palette;

    final String nextValue = _formatTwoDigits(widget.valueListenable.value);
    if (nextValue != _currentValue) {
      _applyNextValue(nextValue, rebuildAll: styleChanged);
    } else if (widget.reduceMotion && _controller.isAnimating) {
      _controller.stop();
      _controller.value = 1.0;
      _previousValue = _currentValue;
      _rebuildLeafCache();
    } else if (styleChanged) {
      _rebuildLeafCache();
    }
  }

  void _onValueChanged() {
    final String nextValue = _formatTwoDigits(widget.valueListenable.value);
    if (nextValue == _currentValue) return;
    setState(() {
      _applyNextValue(nextValue, rebuildAll: false);
    });
  }

  void _applyNextValue(String nextValue, {required bool rebuildAll}) {
    if (widget.reduceMotion) {
      _controller.stop();
      _controller.value = 1.0;
      _previousValue = nextValue;
      _currentValue = nextValue;
      _rebuildLeafCache();
      return;
    }

    if (rebuildAll) {
      _previousValue = _currentValue;
      _currentValue = nextValue;
      _rebuildLeafCache();
    } else {
      _previousValue = _currentValue;
      _prevTopLeaf = _currTopLeaf;
      _prevBottomLeaf = _currBottomLeaf;
      _currentValue = nextValue;
      _currTopLeaf = _createHalfLeaf(value: _currentValue, isTop: true);
      _currBottomLeaf = _createHalfLeaf(value: _currentValue, isTop: false);
    }
    _controller.forward(from: 0.0);
  }

  void _rebuildLeafCache() {
    _currTopLeaf = _createHalfLeaf(value: _currentValue, isTop: true);
    _currBottomLeaf = _createHalfLeaf(value: _currentValue, isTop: false);
    if (_previousValue == _currentValue) {
      _prevTopLeaf = _currTopLeaf;
      _prevBottomLeaf = _currBottomLeaf;
    } else {
      _prevTopLeaf = _createHalfLeaf(value: _previousValue, isTop: true);
      _prevBottomLeaf = _createHalfLeaf(value: _previousValue, isTop: false);
    }
  }

  @override
  void dispose() {
    widget.valueListenable.removeListener(_onValueChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.reduceMotion) {
      return _buildStaticSplitCard();
    }
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, _) {
        if (!_controller.isAnimating || _previousValue == _currentValue) {
          return _buildStaticSplitCard();
        }
        final double t = Curves.easeInOutCubic.transform(
          _controller.value.clamp(0.0, 1.0),
        );
        return _buildAnimated3DFlip(t);
      },
    );
  }

  Widget _buildStaticSplitCard() {
    return Column(
      children: <Widget>[
        Expanded(child: _currTopLeaf),
        Expanded(child: _currBottomLeaf),
      ],
    );
  }

  Widget _buildAnimated3DFlip(double t) {
    const double perspective = 0.0012;
    final bool inFirstHalf = t < 0.5;
    final double halfHeight = widget.height / 2.0;

    if (inFirstHalf) {
      final double halfT = (t * 2.0).clamp(0.0, 1.0);
      final double angle = halfT * (math.pi / 2.0);
      final double cosA = math.cos(angle);
      final double sinA = math.sin(angle);
      // 计算旋转上半叶片的精确透视投影高度，底层新值上半片仅绘已让出区域，杜绝双层半透明叠加重影
      final double denom = math.max(0.25, 1.0 - perspective * halfHeight * sinA);
      final double coveredH = (halfHeight * cosA / denom).clamp(0.0, halfHeight);
      final double exposedTopBottom = (halfHeight - coveredH).clamp(
        0.0,
        halfHeight,
      );

      return Stack(
        fit: StackFit.expand,
        children: <Widget>[
          if (exposedTopBottom > 0.25)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: halfHeight,
              child: ClipRect(
                clipper: _VerticalBandClipper(
                  top: 0.0,
                  bottom: exposedTopBottom,
                ),
                child: _currTopLeaf,
              ),
            ),
          Positioned(
            top: halfHeight,
            left: 0,
            right: 0,
            height: halfHeight,
            child: _prevBottomLeaf,
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: halfHeight,
            child: Transform(
              alignment: Alignment.bottomCenter,
              transform: Matrix4.identity()
                ..setEntry(3, 2, perspective)
                ..rotateX(angle),
              child: _wrapLeafWithShade(_prevTopLeaf, halfT * 0.24),
            ),
          ),
        ],
      );
    }

    final double halfT = ((t - 0.5) * 2.0).clamp(0.0, 1.0);
    final double remaining = 1.0 - halfT;
    final double angle = remaining * (math.pi / 2.0);
    final double cosA = math.cos(angle);
    final double sinA = math.sin(angle);
    // 计算旋转下半叶片的精确透视投影高度，底层旧值下半片仅绘未被盖住区域，杜绝双层半透明叠加重影
    final double denom = math.max(0.25, 1.0 - perspective * halfHeight * sinA);
    final double coveredH = (halfHeight * cosA / denom).clamp(0.0, halfHeight);

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: halfHeight,
          child: _currTopLeaf,
        ),
        if (halfHeight - coveredH > 0.25)
          Positioned(
            top: halfHeight,
            left: 0,
            right: 0,
            height: halfHeight,
            child: ClipRect(
              clipper: _VerticalBandClipper(top: coveredH, bottom: halfHeight),
              child: _prevBottomLeaf,
            ),
          ),
        Positioned(
          top: halfHeight,
          left: 0,
          right: 0,
          height: halfHeight,
          child: Transform(
            alignment: Alignment.topCenter,
            transform: Matrix4.identity()
              ..setEntry(3, 2, perspective)
              ..rotateX(-angle),
            child: _wrapLeafWithShade(_currBottomLeaf, remaining * 0.20),
          ),
        ),
      ],
    );
  }

  Widget _wrapLeafWithShade(Widget leaf, double shadeAlpha) {
    if (shadeAlpha <= 0.001) return leaf;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        leaf,
        ColoredBox(color: Color.fromRGBO(0, 0, 0, shadeAlpha.clamp(0.0, 0.35))),
      ],
    );
  }

  /// 构建可缓存复用的静态半片子树：
  /// - 玻璃底不透明度提至 `0.64~0.70` 确保白底照达标 WCAG；
  /// - 移除内部 `FittedBox`，由精确预约束的等宽字号直接排版，消除每帧重复测量。
  Widget _createHalfLeaf({required String value, required bool isTop}) {
    final Color topTint = widget.palette.glassFillTop;
    final Color bottomTint = widget.palette.glassFillBottom;
    final LinearGradient leafGradient = isTop
        ? LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[
              topTint.withValues(alpha: 0.64),
              topTint.withValues(alpha: 0.67),
            ],
          )
        : LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[
              bottomTint.withValues(alpha: 0.69),
              bottomTint.withValues(alpha: 0.74),
            ],
          );

    final double halfHeight = widget.height / 2.0;
    // 预约束最大字号，确保在 1.15x 系统大字号下两位数恒定不越出牌面宽度，无需每帧 FittedBox 测量。
    final double safeFontSize = math.min(
      widget.fontSize,
      (widget.width - 14.0 * widget.scale) * 0.64,
    );

    return ClipRect(
      child: DecoratedBox(
        decoration: BoxDecoration(gradient: leafGradient),
        child: Stack(
          clipBehavior: Clip.hardEdge,
          fit: StackFit.expand,
          children: <Widget>[
            Positioned(
              top: isTop ? 0.0 : -halfHeight,
              left: 0.0,
              right: 0.0,
              height: widget.height,
              child: Center(
                child: Text(
                  value,
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.displayNumeralStyle(
                    color: widget.textColor,
                    fontSize: safeFontSize,
                    fontWeight: FontWeight.w500,
                    letterSpacing: -2.0 * widget.scale,
                    height: 1.0,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VerticalBandClipper extends CustomClipper<Rect> {
  const _VerticalBandClipper({required this.top, required this.bottom});

  final double top;
  final double bottom;

  @override
  Rect getClip(Size size) {
    final double clampedTop = top.clamp(0.0, size.height);
    final double clampedBottom = bottom.clamp(clampedTop, size.height);
    return Rect.fromLTRB(0.0, clampedTop, size.width, clampedBottom);
  }

  @override
  bool shouldReclip(covariant _VerticalBandClipper oldClipper) {
    return oldClipper.top != top || oldClipper.bottom != bottom;
  }
}

class _MetalMicroHinge extends StatelessWidget {
  const _MetalMicroHinge({required this.width, required this.height});

  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(width),
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Color.fromRGBO(255, 250, 242, 0.24),
            Color.fromRGBO(20, 17, 15, 0.86),
            Color.fromRGBO(255, 248, 238, 0.16),
          ],
        ),
        border: Border.all(
          color: const Color.fromRGBO(255, 255, 255, 0.14),
          width: 0.5,
        ),
      ),
    );
  }
}
