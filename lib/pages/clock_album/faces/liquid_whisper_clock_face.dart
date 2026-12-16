import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../../../models/album_model.dart';
import '../../../theme/theme_typography.dart';
import '../clock_album_models.dart';
import '../system_second_clock_controller.dart';

/// 表盘 5：高透液态玻璃大时钟 + 明信片悄悄话（底部安全区悬浮 `32dp` 大圆角宽胶囊）。
///
/// 性能与自适应规范：
/// - 底层静态磨砂玻璃（`BackdropFilter.grouped` + 静态 `ImageFilter.blur`）置于 `Stack` 底层
///   `Positioned.fill` 独立静态兄弟层，动态时间与 `:SS` 位于同级前景独立 [RepaintBoundary] 内，
///   每秒跳变绝不拖累巨幅背景模糊重绘；
/// - 窄屏（`availW < 420`）自动切换为上下两段紧凑排版，且内嵌天数芯片支持 `Flexible(ellipsis)`，
///   彻底杜绝 `320×568` 等极窄屏 `RenderFlex` 溢出；
/// - `reduceMotion` 开启时秒数直接静态瞬切；落款不透明度 `>= 0.80` 达标 WCAG；
/// - 有悄悄话展宽至最多 `880dp`，无悄悄话平滑收缩为精致短胶囊，绝不出现空态占位文案。
class LiquidWhisperClockFace extends StatelessWidget {
  const LiquidWhisperClockFace({
    super.key,
    required this.controller,
    required this.displayContext,
  });

  final SystemSecondClockController controller;
  final ClockPhotoDisplayContext displayContext;

  static final ImageFilter _capsuleBlurFilter = ImageFilter.blur(
    sigmaX: 18.0,
    sigmaY: 18.0,
  );

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final double contentOpacity = displayContext.clockContentOpacity;
    final ClockThemePalette palette = displayContext.effectivePalette;
    final WhisperNote? latestWhisper = displayContext.latestWhisper;
    final bool hasWhisper = latestWhisper != null;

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

          final bool useVerticalStack = availW < 420.0;

          final double maxHorizontalBudget = (availW - 32.0).clamp(
            240.0,
            hasWhisper ? 880.0 : 740.0,
          );
          final double widthScale = useVerticalStack
              ? (maxHorizontalBudget / 420.0).clamp(0.56, 0.88)
              : hasWhisper
              ? (maxHorizontalBudget / 820.0).clamp(0.56, 1.06)
              : (maxHorizontalBudget / 700.0).clamp(0.56, 1.06);
          final double heightScale = (availH / 640.0).clamp(0.60, 1.08);
          final double scale = math
              .min(widthScale, heightScale)
              .clamp(0.54, 1.06);

          final double capsuleRadius = (32.0 * scale).clamp(20.0, 32.0);
          final double mainFontSize = useVerticalStack
              ? (76.0 * scale).clamp(44.0, 74.0)
              : (98.0 * scale).clamp(48.0, 108.0);
          final double secFontSize = useVerticalStack
              ? (28.0 * scale).clamp(16.0, 28.0)
              : (34.0 * scale).clamp(18.0, 38.0);
          final double dividerHeight = (90.0 * scale).clamp(52.0, 104.0);
          final double padH = useVerticalStack
              ? (20.0 * scale).clamp(14.0, 22.0)
              : (hasWhisper ? 32.0 : 28.0) * scale;
          final double padV = useVerticalStack
              ? (16.0 * scale).clamp(12.0, 18.0)
              : (hasWhisper ? 24.0 : 20.0) * scale;
          final double dividerPadH = (hasWhisper ? 24.0 : 22.0) * scale;
          final double innerContentBudget = math.max(
            180.0,
            maxHorizontalBudget - padH * 2.0 - 2.0,
          );
          final double dividerSpace = dividerPadH * 2.0 + 0.7;
          final double usableColumnsWidth = math.max(
            120.0,
            innerContentBudget - dividerSpace,
          );
          // 宽屏双栏时保证左侧主时钟字号稳定一致，并在宽体/窄屏下自动等比缩放防溢出
          final double maxTimeWidth = hasWhisper
              ? math.min(372.0 * scale, usableColumnsWidth * 0.50)
              : math.min(372.0 * scale, usableColumnsWidth * 0.62);
          final double maxCompactRightWidth = math.max(
            80.0,
            usableColumnsWidth - maxTimeWidth,
          );

          final Color midGlass =
              Color.lerp(palette.glassFillTop, palette.glassFillBottom, 0.45) ??
              palette.glassFillTop;

          final Widget foregroundContent = useVerticalStack
              ? _buildCompactVerticalLayout(
                  latestWhisper: latestWhisper,
                  scale: scale,
                  mainFontSize: mainFontSize,
                  secFontSize: secFontSize,
                  contentOpacity: contentOpacity,
                  palette: palette,
                )
              : _buildWideHorizontalLayout(
                  latestWhisper: latestWhisper,
                  hasWhisper: hasWhisper,
                  scale: scale,
                  mainFontSize: mainFontSize,
                  secFontSize: secFontSize,
                  dividerHeight: dividerHeight,
                  dividerPadH: dividerPadH,
                  maxTimeWidth: maxTimeWidth,
                  maxCompactRightWidth: maxCompactRightWidth,
                  contentOpacity: contentOpacity,
                  palette: palette,
                );

          return Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 16.0 * scale,
              vertical: 6.0 * scale,
            ),
            child: _buildOptionalAnimatedSize(
              reduceMotion: displayContext.reduceMotion,
              duration: const Duration(milliseconds: 280),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxHorizontalBudget),
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(capsuleRadius),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: const Color(0xFF000000).withValues(alpha: 0.30),
                        blurRadius: 28.0 * scale,
                        offset: Offset(0, 12.0 * scale),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(capsuleRadius),
                    child: Stack(
                      children: <Widget>[
                        // 底层静态磨砂玻璃兄弟层：使用 BackdropFilter.grouped 共享采样，
                        // 与前景动态时间/秒数层解耦，每秒跳变绝不触发整幅模糊重绘。
                        Positioned.fill(
                          child: RepaintBoundary(
                            child: BackdropFilter.grouped(
                              filter: _capsuleBlurFilter,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(
                                    capsuleRadius,
                                  ),
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: <Color>[
                                      palette.glassFillTop.withValues(
                                        alpha: 0.58,
                                      ),
                                      midGlass.withValues(alpha: 0.56),
                                      palette.glassFillBottom.withValues(
                                        alpha: 0.64,
                                      ),
                                    ],
                                  ),
                                  border: Border.all(
                                    color: palette.glassBorder.withValues(
                                      alpha: 0.28 * contentOpacity,
                                    ),
                                    width: 1.0,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        // 顶部 1px 柔和受光边（静态兄弟层）
                        Positioned(
                          top: 0,
                          left: capsuleRadius * 0.6,
                          right: capsuleRadius * 0.6,
                          child: IgnorePointer(
                            child: Container(
                              height: 1.0,
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  colors: <Color>[
                                    palette.textPrimary.withValues(alpha: 0.0),
                                    palette.textPrimary.withValues(
                                      alpha: 0.36 * contentOpacity,
                                    ),
                                    palette.textPrimary.withValues(alpha: 0.0),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        // 前景内容层（时间与右侧信息各自隔离在独立 RepaintBoundary 内）
                        Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: padH,
                            vertical: padV,
                          ),
                          child: foregroundContent,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  static Widget _buildOptionalAnimatedSize({
    required bool reduceMotion,
    required Duration duration,
    required Widget child,
  }) {
    if (reduceMotion) return child;
    return AnimatedSize(
      duration: duration,
      curve: Curves.easeOutCubic,
      child: child,
    );
  }

  /// 宽屏双栏布局（`availW >= 420`）。
  Widget _buildWideHorizontalLayout({
    required WhisperNote? latestWhisper,
    required bool hasWhisper,
    required double scale,
    required double mainFontSize,
    required double secFontSize,
    required double dividerHeight,
    required double dividerPadH,
    required double maxTimeWidth,
    required double maxCompactRightWidth,
    required double contentOpacity,
    required ClockThemePalette palette,
  }) {
    return Row(
      mainAxisSize: hasWhisper ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        // 左侧大号 HH : MM + 基线强调色 :SS（独立 RepaintBoundary）
        RepaintBoundary(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxTimeWidth),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: _buildTimeSection(
                scale: scale,
                mainFontSize: mainFontSize,
                secFontSize: secFontSize,
                contentOpacity: contentOpacity,
                palette: palette,
              ),
            ),
          ),
        ),
        // 中间 0.7px 半透渐隐竖线
        Padding(
          padding: EdgeInsets.symmetric(horizontal: dividerPadH),
          child: Container(
            width: 0.7,
            height: dividerHeight,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: <Color>[
                  palette.textPrimary.withValues(alpha: 0.06 * contentOpacity),
                  palette.textPrimary.withValues(alpha: 0.30 * contentOpacity),
                  palette.textPrimary.withValues(alpha: 0.06 * contentOpacity),
                ],
              ),
            ),
          ),
        ),
        // 右侧情感内容（有悄悄话占剩余宽，无悄悄话紧凑自适应）
        if (hasWhisper && latestWhisper != null)
          Expanded(
            child: RepaintBoundary(
              child: _buildWhisperSection(
                whisper: latestWhisper,
                scale: scale,
                contentOpacity: contentOpacity,
                palette: palette,
              ),
            ),
          )
        else
          Flexible(
            child: RepaintBoundary(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxCompactRightWidth),
                child: _buildCompactFallbackSection(
                  scale: scale,
                  contentOpacity: contentOpacity,
                  palette: palette,
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// 极窄屏上下两段紧凑布局（`availW < 420`，彻底消除 `320×568` 右栏挤压与溢出风险）。
  Widget _buildCompactVerticalLayout({
    required WhisperNote? latestWhisper,
    required double scale,
    required double mainFontSize,
    required double secFontSize,
    required double contentOpacity,
    required ClockThemePalette palette,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        RepaintBoundary(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: _buildTimeSection(
              scale: scale,
              mainFontSize: mainFontSize,
              secFontSize: secFontSize,
              contentOpacity: contentOpacity,
              palette: palette,
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(vertical: (10.0 * scale).clamp(7.0, 12.0)),
          child: Container(
            height: 0.7,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: <Color>[
                  palette.textPrimary.withValues(alpha: 0.28 * contentOpacity),
                  palette.textPrimary.withValues(alpha: 0.14 * contentOpacity),
                  palette.textPrimary.withValues(alpha: 0.0),
                ],
              ),
            ),
          ),
        ),
        RepaintBoundary(
          child: latestWhisper != null
              ? _buildWhisperSection(
                  whisper: latestWhisper,
                  scale: scale,
                  contentOpacity: contentOpacity,
                  palette: palette,
                )
              : _buildCompactFallbackSection(
                  scale: scale,
                  contentOpacity: contentOpacity,
                  palette: palette,
                ),
        ),
      ],
    );
  }

  Widget _buildTimeSection({
    required double scale,
    required double mainFontSize,
    required double secFontSize,
    required double contentOpacity,
    required ClockThemePalette palette,
  }) {
    final TextStyle mainStyle = ThemeTypography.displayNumeralStyle(
      color: palette.textPrimary.withValues(alpha: 0.98 * contentOpacity),
      fontSize: mainFontSize,
      fontWeight: FontWeight.w500,
      letterSpacing: -2.2 * scale,
      height: 1.0,
    );

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: <Widget>[
        RepaintBoundary(
          child: ValueListenableBuilder<int>(
            valueListenable: controller.hourNotifier,
            builder: (BuildContext context, int hour, _) {
              final String text = hour.toString().padLeft(2, '0');
              if (displayContext.reduceMotion) {
                return Text(text, maxLines: 1, softWrap: false, style: mainStyle);
              }
              return AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: Text(
                  text,
                  key: ValueKey<String>(text),
                  maxLines: 1,
                  softWrap: false,
                  style: mainStyle,
                ),
              );
            },
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: 5.0 * scale),
          child: Transform.translate(
            offset: Offset(0, -mainFontSize * 0.06),
            child: Text(
              ':',
              maxLines: 1,
              softWrap: false,
              style: mainStyle.copyWith(
                fontSize: mainFontSize * 0.90,
                fontWeight: FontWeight.w400,
                color: palette.textPrimary.withValues(
                  alpha: 0.88 * contentOpacity,
                ),
              ),
            ),
          ),
        ),
        RepaintBoundary(
          child: ValueListenableBuilder<int>(
            valueListenable: controller.minuteNotifier,
            builder: (BuildContext context, int minute, _) {
              final String text = minute.toString().padLeft(2, '0');
              if (displayContext.reduceMotion) {
                return Text(text, maxLines: 1, softWrap: false, style: mainStyle);
              }
              return AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: Text(
                  text,
                  key: ValueKey<String>(text),
                  maxLines: 1,
                  softWrap: false,
                  style: mainStyle,
                ),
              );
            },
          ),
        ),
        if (displayContext.showSeconds)
          Padding(
            padding: EdgeInsets.only(left: 7.0 * scale),
            child: RepaintBoundary(
              key: const Key('clock_seconds_display'),
              child: ValueListenableBuilder<int>(
                valueListenable: controller.secondNotifier,
                builder: (BuildContext context, int second, _) {
                  final String text = ':${second.toString().padLeft(2, '0')}';
                  final TextStyle secStyle =
                      ThemeTypography.displayNumeralStyle(
                        color: palette.accentInk.withValues(
                          alpha: 0.95 * contentOpacity,
                        ),
                        fontSize: secFontSize,
                        fontWeight: FontWeight.w500,
                        letterSpacing: -0.5 * scale,
                        height: 1.0,
                      );
                  if (displayContext.reduceMotion) {
                    return Text(
                      text,
                      maxLines: 1,
                      softWrap: false,
                      style: secStyle,
                    );
                  }
                  return AnimatedSwitcher(
                    duration: const Duration(milliseconds: 120),
                    child: Text(
                      text,
                      key: ValueKey<String>(text),
                      maxLines: 1,
                      softWrap: false,
                      style: secStyle,
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildWhisperSection({
    required WhisperNote whisper,
    required double scale,
    required double contentOpacity,
    required ClockThemePalette palette,
  }) {
    final String? daysLabel = _resolveDaysLabel(displayContext);
    final String signature = _buildWhisperSignature(whisper, displayContext);
    final String bodyText = whisper.text.trim();
    final String quotedBody =
        (bodyText.startsWith('「') && bodyText.endsWith('」'))
        ? bodyText
        : '「$bodyText」';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // 上排：YYYY.MM.DD · 星期X · 农历XX + 内嵌轻玻璃天数小丸
        RepaintBoundary(
          child: ValueListenableBuilder<ClockDateSnapshot>(
            valueListenable: controller.dateSnapshotNotifier,
            builder: (BuildContext context, ClockDateSnapshot snap, _) {
              return Wrap(
                spacing: 10.0 * scale,
                runSpacing: 6.0 * scale,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    displayContext.withAnniversary(snap.fullMetaLine),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.numeralStyle(
                      color: palette.textSecondary.withValues(
                        alpha: 0.88 * contentOpacity,
                      ),
                      fontSize: (13.0 * scale).clamp(10.0, 14.5),
                      fontWeight: FontWeight.w400,
                      letterSpacing: 0.45 * scale,
                      height: 1.2,
                    ),
                  ),
                  if (daysLabel != null)
                    _InlineTogetherChip(
                      label: daysLabel,
                      showHeart: displayContext.isCouplePaired,
                      scale: scale,
                      contentOpacity: contentOpacity,
                      palette: palette,
                    ),
                ],
              );
            },
          ),
        ),
        SizedBox(height: 10.0 * scale),
        // 中间：最多 2 行悄悄话正文
        Text(
          quotedBody,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: ThemeTypography.bodyStyle(
            color: palette.textPrimary.withValues(alpha: 0.96 * contentOpacity),
            fontSize: (16.5 * scale).clamp(12.0, 18.0),
            fontWeight: FontWeight.w400,
            letterSpacing: 0.2 * scale,
            height: 1.45,
          ),
        ),
        SizedBox(height: 8.0 * scale),
        // 底部落款：不透明度提至 >= 0.80 满足亮底照片 WCAG AA 对比度
        Text(
          signature,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: ThemeTypography.editorialCaptionStyle(
            color: palette.textSecondary.withValues(
              alpha: 0.84 * contentOpacity,
            ),
            fontSize: (12.0 * scale).clamp(9.5, 13.5),
            fontWeight: FontWeight.w400,
            letterSpacing: 0.35 * scale,
            height: 1.25,
          ),
        ),
      ],
    );
  }

  /// 无悄悄话时的优雅紧凑短胶囊内容（不展示任何空态占位字样）。
  Widget _buildCompactFallbackSection({
    required double scale,
    required double contentOpacity,
    required ClockThemePalette palette,
  }) {
    final String? daysLabel = _resolveDaysLabel(displayContext);
    final String? anniversary = displayContext.anniversaryCountdownLabel;
    final String story = _resolveCompactStory(displayContext);
    final bool isBareDateOnly =
        daysLabel == null && anniversary == null && story.isEmpty;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        RepaintBoundary(
          child: ValueListenableBuilder<ClockDateSnapshot>(
            valueListenable: controller.dateSnapshotNotifier,
            builder: (BuildContext context, ClockDateSnapshot snap, _) {
              if (isBareDateOnly) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      snap.dateKey,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.numeralStyle(
                        color: palette.textPrimary.withValues(
                          alpha: 0.96 * contentOpacity,
                        ),
                        fontSize: (16.5 * scale).clamp(11.5, 18.0),
                        fontWeight: FontWeight.w500,
                        letterSpacing: 0.7 * scale,
                        height: 1.25,
                      ),
                    ),
                    SizedBox(height: 6.0 * scale),
                    Text(
                      displayContext.withAnniversary(snap.weekdayAndLunarLine),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: palette.textSecondary.withValues(
                          alpha: 0.86 * contentOpacity,
                        ),
                        fontSize: (13.5 * scale).clamp(10.0, 15.0),
                        fontWeight: FontWeight.w400,
                        letterSpacing: 0.35 * scale,
                        height: 1.3,
                      ),
                    ),
                  ],
                );
              }
              return FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                displayContext.withAnniversary(snap.fullMetaLine),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.numeralStyle(
                  color: palette.textPrimary.withValues(
                    alpha: 0.90 * contentOpacity,
                  ),
                  fontSize: (13.5 * scale).clamp(10.0, 15.0),
                  fontWeight: FontWeight.w400,
                  letterSpacing: 0.45 * scale,
                  height: 1.25,
                ),
                ),
              );
            },
          ),
        ),
        if (daysLabel != null || anniversary != null) ...<Widget>[
          SizedBox(height: 8.0 * scale),
          Wrap(
            spacing: 8.0 * scale,
            runSpacing: 6.0 * scale,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              if (daysLabel != null)
                _InlineTogetherChip(
                  label: daysLabel,
                  showHeart: displayContext.isCouplePaired,
                  scale: scale,
                  contentOpacity: contentOpacity,
                  palette: palette,
                ),
              if (anniversary != null)
                Text(
                  anniversary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: palette.accentInk.withValues(
                      alpha: 0.92 * contentOpacity,
                    ),
                    fontSize: (12.5 * scale).clamp(9.5, 14.0),
                    fontWeight: FontWeight.w400,
                    letterSpacing: 0.3 * scale,
                    height: 1.25,
                  ),
                ),
            ],
          ),
        ],
        if (story.isNotEmpty) ...<Widget>[
          SizedBox(height: 8.0 * scale),
          Text(
            story,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.editorialCaptionStyle(
              color: palette.textSecondary.withValues(
                alpha: 0.86 * contentOpacity,
              ),
              fontSize: (13.5 * scale).clamp(10.0, 15.0),
              fontWeight: FontWeight.w400,
              letterSpacing: 0.25 * scale,
              height: 1.3,
            ),
          ),
        ],
      ],
    );
  }

  static String? _resolveDaysLabel(ClockPhotoDisplayContext ctx) {
    final int? days = ctx.togetherDays;
    if (days == null || days <= 0) return null;
    return ctx.isCouplePaired ? '相伴 $days 天' : '记录 $days 天';
  }

  static String _buildWhisperSignature(
    WhisperNote whisper,
    ClockPhotoDisplayContext ctx,
  ) {
    final String author = whisper.author.trim();
    final String authorPart = author.isNotEmpty ? author : '明信片悄悄话';
    final String? anniversary = ctx.anniversaryCountdownLabel;
    if (anniversary != null) {
      return '—— $authorPart · $anniversary';
    }
    final String location = ctx.effectiveLocationCaption;
    if (location.isNotEmpty) {
      return '—— $authorPart · $location';
    }
    return '—— $authorPart';
  }

  static String _resolveCompactStory(ClockPhotoDisplayContext ctx) {
    final String photoCaption = ctx.photo?.caption.trim() ?? '';
    final String location = ctx.effectiveLocationCaption;
    if (location.isNotEmpty &&
        photoCaption.isNotEmpty &&
        location != photoCaption) {
      return '$location · $photoCaption';
    }
    if (photoCaption.isNotEmpty) return photoCaption;
    return location;
  }
}

class _InlineTogetherChip extends StatelessWidget {
  const _InlineTogetherChip({
    required this.label,
    required this.showHeart,
    required this.scale,
    required this.contentOpacity,
    required this.palette,
  });

  final String label;
  final bool showHeart;
  final double scale;
  final double contentOpacity;
  final ClockThemePalette palette;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: 10.0 * scale,
        vertical: 3.5 * scale,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999.0),
        color: palette.textPrimary.withValues(alpha: 0.16 * contentOpacity),
        border: Border.all(
          color: palette.glassBorder.withValues(alpha: 0.24 * contentOpacity),
          width: 0.65,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (showHeart) ...<Widget>[
            Icon(
              Icons.favorite_rounded,
              size: (11.0 * scale).clamp(8.5, 13.0),
              color: palette.textPrimary.withValues(
                alpha: 0.94 * contentOpacity,
              ),
            ),
            SizedBox(width: 4.5 * scale),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.editorialCaptionStyle(
                color: palette.textPrimary.withValues(
                  alpha: 0.94 * contentOpacity,
                ),
                fontSize: (11.8 * scale).clamp(9.5, 13.0),
                fontWeight: FontWeight.w400,
                letterSpacing: 0.25 * scale,
                height: 1.15,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
