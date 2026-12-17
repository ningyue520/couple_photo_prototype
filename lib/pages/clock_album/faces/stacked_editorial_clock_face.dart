import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../models/anniversary_item.dart';
import '../../../theme/theme_typography.dart';
import '../clock_album_models.dart';
import '../system_second_clock_controller.dart';

/// 表盘 3：高定画报双层错落大数字时钟。
///
/// 视觉结构：
/// - 中央上下错落大数字：上层 `HH`（`164sp` 缩放、`w400` 主题主白，通过参与布局测量的 `Padding` 左偏），
///   下层 `MM`（`164sp` 缩放、`w600` 主题强调色，通过参与布局测量的 `Padding` 右偏），行高 `0.86`，
///   配合左右各 `14dp` 留白彻底根治 `@1.15x` 大字号下 `.SS` 压穿右侧竖线；
/// - 下层 `MM` 右下角基线轻排 `.SS`（`40sp` 缩放，独立 `RepaintBoundary`，`reduceMotion` 下瞬切）；
/// - 左侧以 `0.8px` 带深影极细竖线护持日期农历（支持 `maxLines: 2`）；右侧有数据时呈纪念日/地点，
///   倒数数字与标题拆行永不截断 `'N 天'`，无数据时优雅收起右栏。
class StackedEditorialClockFace extends StatelessWidget {
  const StackedEditorialClockFace({
    super.key,
    required this.controller,
    required this.displayContext,
  });

  final SystemSecondClockController controller;
  final ClockPhotoDisplayContext displayContext;

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final double contentOpacity = displayContext.clockContentOpacity;
    final ClockThemePalette palette = displayContext.effectivePalette;
    final Color primaryInk = palette.textPrimary;
    final Color secondaryInk = palette.textSecondary;
    final Color accentInk = palette.accentInk;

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

          final _EditorialSideCopy? rightCopy = _resolveRightCopy(
            displayContext,
          );
          final bool showRightColumn = rightCopy != null;

          // 基准：左栏(184) + 竖线 + 左右各 14dp 呼吸留白 + 对称中央舞台(420) + 可选右栏
          final double baseWidth = showRightColumn ? 856.0 : 656.0;
          const double baseHeight = 310.0;
          final double fitW = ((availW - 28.0).clamp(260.0, 2400.0)) / baseWidth;
          final double fitH = ((availH - 24.0).clamp(180.0, 1600.0)) / baseHeight;
          final double visualTarget = math.min(
            availW / 1120.0,
            availH / 760.0,
          );
          final double scale = math
              .min(math.min(fitW, fitH), visualTarget.clamp(0.54, 1.12))
              .clamp(0.45, 1.12);

          final double heroFontSize = 164.0 * scale;
          final double secFontSize = 40.0 * scale;
          final double sideWidth = 184.0 * scale;
          final double dividerHeight = 68.0 * scale;
          final double stageSideGap = 14.0 * scale;
          // 对称中央舞台固定宽度，确保开关秒数时左右竖线与 HH/MM 严格对称零跳动
          final double centerStageWidth = 420.0 * scale;

          // 近距深色接触影 + 远距柔和影，保障纯白照高对比度
          final List<Shadow> heroShadows = <Shadow>[
            Shadow(
              offset: Offset(0, 1.5 * scale),
              blurRadius: 4.0 * scale,
              color: Color.fromRGBO(0, 0, 0, 0.62 * contentOpacity),
            ),
            Shadow(
              offset: Offset(0, 8.0 * scale),
              blurRadius: 26.0 * scale,
              color: Color.fromRGBO(0, 0, 0, 0.38 * contentOpacity),
            ),
          ];

          // 侧栏位于局部椭圆暗晕边缘：夜间护眼（0.64）下将小字与标题不透明度钳位至 >= 0.72，
          // 兼顾白天视觉层次与夜间纯白底边缘可读性。
          final double sideKickerAlpha = (0.86 * contentOpacity).clamp(
            0.72,
            1.0,
          );
          final double sideSublineAlpha = (0.90 * contentOpacity).clamp(
            0.76,
            1.0,
          );
          final double sideHeadlineAlpha = (0.96 * contentOpacity).clamp(
            0.82,
            1.0,
          );
          final double sideCountdownAlpha = (0.95 * contentOpacity).clamp(
            0.82,
            1.0,
          );

          final List<Shadow> metaShadows = <Shadow>[
            Shadow(
              offset: Offset(0, 1.0 * scale),
              blurRadius: 3.5 * scale,
              color: Color.fromRGBO(
                0,
                0,
                0,
                (0.66 * contentOpacity).clamp(0.54, 0.72),
              ),
            ),
            Shadow(
              offset: Offset(0, 2.0 * scale),
              blurRadius: 9.0 * scale,
              color: Color.fromRGBO(
                0,
                0,
                0,
                (0.46 * contentOpacity).clamp(0.36, 0.52),
              ),
            ),
          ];

          return Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 14.0 * scale,
              vertical: 6.0 * scale,
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  // 左侧杂志栏（右对齐）+ 0.8px 带深影极细竖线
                  RepaintBoundary(
                    child: SizedBox(
                      width: sideWidth,
                      child: ValueListenableBuilder<ClockDateSnapshot>(
                        valueListenable: controller.dateSnapshotNotifier,
                        builder:
                            (BuildContext context, ClockDateSnapshot snap, _) {
                              return Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: <Widget>[
                                  Text(
                                    'DATE',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: ThemeTypography.monoMetaStyle(
                                      color: secondaryInk.withValues(
                                        alpha: sideKickerAlpha,
                                      ),
                                      fontSize: (11.0 * scale).clamp(9.0, 13.0),
                                      fontWeight: FontWeight.w500,
                                      letterSpacing: 2.0 * scale,
                                      height: 1.2,
                                    ).copyWith(shadows: metaShadows),
                                  ),
                                  SizedBox(height: 6.0 * scale),
                                  Text(
                                    snap.dateKey,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.right,
                                    style: ThemeTypography.numeralStyle(
                                      color: primaryInk.withValues(
                                        alpha: sideHeadlineAlpha,
                                      ),
                                      fontSize: (15.5 * scale).clamp(10.5, 18.0),
                                      fontWeight: FontWeight.w500,
                                      letterSpacing: 0.8 * scale,
                                      height: 1.25,
                                    ).copyWith(shadows: metaShadows),
                                  ),
                                  SizedBox(height: 4.0 * scale),
                                  Text(
                                    displayContext.withAnniversary(snap.weekdayAndLunarLine),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.right,
                                    style:
                                        ThemeTypography.editorialCaptionStyle(
                                          color: secondaryInk.withValues(
                                            alpha: sideSublineAlpha,
                                          ),
                                          fontSize: (13.0 * scale).clamp(
                                            9.5,
                                            15.5,
                                          ),
                                          fontWeight: FontWeight.w400,
                                          letterSpacing: 0.4 * scale,
                                          height: 1.25,
                                        ).copyWith(shadows: metaShadows),
                                  ),
                                ],
                              );
                            },
                      ),
                    ),
                  ),
                  SizedBox(width: 14.0 * scale),
                  _EditorialHairlineRule(
                    height: dividerHeight,
                    opacity: contentOpacity,
                    color: primaryInk,
                  ),
                  // 中央舞台左呼吸留白 14dp
                  SizedBox(width: stageSideGap),
                  // 固定对称中央舞台：用参与 FittedBox 布局测量的 Padding 替代 Transform.translate，
                  // 彻底杜绝 @1.15x 大字号下 .SS 绘制越界压穿右侧竖线。
                  SizedBox(
                    width: centerStageWidth,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.center,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: <Widget>[
                          // 上层 HH（通过右侧 Padding 44dp 实现相对居中 -22dp 错落，参与布局测量）
                          Padding(
                            padding: EdgeInsets.only(right: 44.0 * scale),
                            child: RepaintBoundary(
                              child: ValueListenableBuilder<int>(
                                valueListenable: controller.hourNotifier,
                                builder: (BuildContext context, int hour, _) {
                                  final String text = hour.toString().padLeft(
                                    2,
                                    '0',
                                  );
                                  final TextStyle hhStyle =
                                      ThemeTypography.displayNumeralStyle(
                                        color: primaryInk.withValues(
                                          alpha: 0.98 * contentOpacity,
                                        ),
                                        fontSize: heroFontSize,
                                        fontWeight: FontWeight.w400,
                                        letterSpacing: -4.0 * scale,
                                        height: 0.86,
                                      ).copyWith(shadows: heroShadows);
                                  if (displayContext.reduceMotion) {
                                    return Text(
                                      text,
                                      maxLines: 1,
                                      softWrap: false,
                                      style: hhStyle,
                                    );
                                  }
                                  return AnimatedSwitcher(
                                    duration: const Duration(milliseconds: 220),
                                    child: Text(
                                      text,
                                      key: ValueKey<String>(text),
                                      maxLines: 1,
                                      softWrap: false,
                                      style: hhStyle,
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                          // 下层 MM（通过左侧 Padding 52dp 实现相对居中 +26dp 错落，参与布局测量）+ .SS
                          Padding(
                            padding: EdgeInsets.only(left: 52.0 * scale),
                            child: Builder(
                              builder: (BuildContext context) {
                                final TextStyle secStyle =
                                    ThemeTypography.displayNumeralStyle(
                                      color: secondaryInk.withValues(
                                        alpha: 0.88 * contentOpacity,
                                      ),
                                      fontSize: secFontSize,
                                      fontWeight: FontWeight.w400,
                                      letterSpacing: -0.5 * scale,
                                      height: 1.0,
                                    ).copyWith(shadows: metaShadows);
                                return Row(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment:
                                      CrossAxisAlignment.baseline,
                                  textBaseline: TextBaseline.alphabetic,
                                  children: <Widget>[
                                    if (displayContext.showSeconds)
                                      Visibility(
                                        visible: false,
                                        maintainSize: true,
                                        maintainAnimation: true,
                                        maintainState: true,
                                        child: Padding(
                                          padding: EdgeInsets.only(
                                            right: 6.0 * scale,
                                          ),
                                          child: Text(
                                            '.00',
                                            maxLines: 1,
                                            softWrap: false,
                                            style: secStyle,
                                          ),
                                        ),
                                      ),
                                    RepaintBoundary(
                                      child: ValueListenableBuilder<int>(
                                        valueListenable:
                                            controller.minuteNotifier,
                                        builder:
                                            (
                                              BuildContext context,
                                              int minute,
                                              _,
                                            ) {
                                              final String text = minute
                                                  .toString()
                                                  .padLeft(2, '0');
                                              final TextStyle mmStyle =
                                                  ThemeTypography.displayNumeralStyle(
                                                    color: accentInk.withValues(
                                                      alpha:
                                                          0.97 * contentOpacity,
                                                    ),
                                                    fontSize: heroFontSize,
                                                    fontWeight: FontWeight.w600,
                                                    letterSpacing: -4.0 * scale,
                                                    height: 0.86,
                                                  ).copyWith(
                                                    shadows: heroShadows,
                                                  );
                                              if (displayContext.reduceMotion) {
                                                return Text(
                                                  text,
                                                  maxLines: 1,
                                                  softWrap: false,
                                                  style: mmStyle,
                                                );
                                              }
                                              return AnimatedSwitcher(
                                                duration: const Duration(
                                                  milliseconds: 220,
                                                ),
                                                child: Text(
                                                  text,
                                                  key: ValueKey<String>(text),
                                                  maxLines: 1,
                                                  softWrap: false,
                                                  style: mmStyle,
                                                ),
                                              );
                                            },
                                      ),
                                    ),
                                    if (displayContext.showSeconds)
                                      Padding(
                                        padding: EdgeInsets.only(
                                          left: 6.0 * scale,
                                        ),
                                        child: RepaintBoundary(
                                          key: const Key(
                                            'clock_seconds_display',
                                          ),
                                          child: ValueListenableBuilder<int>(
                                            valueListenable:
                                                controller.secondNotifier,
                                            builder:
                                                (
                                                  BuildContext context,
                                                  int sec,
                                                  _,
                                                ) {
                                                  final String text =
                                                      '.${sec.toString().padLeft(2, '0')}';
                                                  if (displayContext
                                                      .reduceMotion) {
                                                    return Text(
                                                      text,
                                                      maxLines: 1,
                                                      softWrap: false,
                                                      style: secStyle,
                                                    );
                                                  }
                                                  return AnimatedSwitcher(
                                                    duration: const Duration(
                                                      milliseconds: 120,
                                                    ),
                                                    child: Text(
                                                      text,
                                                      key: ValueKey<String>(
                                                        text,
                                                      ),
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
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // 右侧杂志栏（无纪念日且无地点/故事空态时优雅收起，绝不硬编码占位文案）
                  if (showRightColumn) ...<Widget>[
                    // 中央舞台右呼吸留白 14dp
                    SizedBox(width: stageSideGap),
                    _EditorialHairlineRule(
                      height: dividerHeight,
                      opacity: contentOpacity,
                      color: primaryInk,
                    ),
                    SizedBox(width: 14.0 * scale),
                    RepaintBoundary(
                      child: SizedBox(
                        width: sideWidth,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              rightCopy.kicker,
                              maxLines: 1,
                              softWrap: false,
                              style: ThemeTypography.monoMetaStyle(
                                color: secondaryInk.withValues(
                                  alpha: sideKickerAlpha,
                                ),
                                fontSize: (11.0 * scale).clamp(9.0, 13.0),
                                fontWeight: FontWeight.w500,
                                letterSpacing: 2.0 * scale,
                                height: 1.2,
                              ).copyWith(shadows: metaShadows),
                            ),
                            SizedBox(height: 6.0 * scale),
                            Text(
                              rightCopy.headline,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.editorialCaptionStyle(
                                color: primaryInk.withValues(
                                  alpha: sideHeadlineAlpha,
                                ),
                                fontSize: (15.5 * scale).clamp(10.5, 18.0),
                                fontWeight: FontWeight.w500,
                                letterSpacing: 0.6 * scale,
                                height: 1.25,
                              ).copyWith(shadows: metaShadows),
                            ),
                            if (rightCopy.countdownLine != null) ...<Widget>[
                              SizedBox(height: 4.0 * scale),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  rightCopy.countdownLine!,
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.numeralStyle(
                                    color: accentInk.withValues(
                                      alpha: sideCountdownAlpha,
                                    ),
                                    fontSize: (13.5 * scale).clamp(9.5, 16.0),
                                    fontWeight: FontWeight.w500,
                                    letterSpacing: 0.4 * scale,
                                    height: 1.25,
                                  ).copyWith(shadows: metaShadows),
                                ),
                              ),
                            ],
                            if (rightCopy.subline.isNotEmpty) ...<Widget>[
                              SizedBox(height: 4.0 * scale),
                              Text(
                                rightCopy.subline,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.editorialCaptionStyle(
                                  color: secondaryInk.withValues(
                                    alpha: sideSublineAlpha,
                                  ),
                                  fontSize: (13.0 * scale).clamp(9.5, 15.5),
                                  fontWeight: FontWeight.w400,
                                  letterSpacing: 0.4 * scale,
                                  height: 1.25,
                                ).copyWith(shadows: metaShadows),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  static _EditorialSideCopy? _resolveRightCopy(ClockPhotoDisplayContext ctx) {
    final int? days = ctx.footerDays;
    final String? daysLabel = (days != null && days > 0)
        ? (ctx.isCouplePaired ? '相伴 $days 天' : '记录 $days 天')
        : null;
    final ({String titleLine, String countdownLine})? splitAnn =
        ctx.dateShowsCountdown ? null : _splitEditorialAnniversary(ctx.nearestAnniversary);
    final String location = ctx.effectiveLocationCaption;

    if (daysLabel != null) {
      return _EditorialSideCopy(
        kicker: ctx.isCouplePaired ? 'TOGETHER' : 'DAYS',
        headline: daysLabel,
        countdownLine: splitAnn?.countdownLine,
        subline: splitAnn != null ? splitAnn.titleLine : location,
      );
    }
    if (splitAnn != null) {
      return _EditorialSideCopy(
        kicker: 'COUNTDOWN',
        headline: splitAnn.titleLine,
        countdownLine: splitAnn.countdownLine,
        subline: location,
      );
    }
    if (location.isNotEmpty) {
      final String photoCaption = ctx.photo?.caption.trim() ?? '';
      final String subline =
          photoCaption.isNotEmpty && photoCaption != location
          ? photoCaption
          : '';
      return _EditorialSideCopy(
        kicker: 'MOMENT',
        headline: location,
        subline: subline,
      );
    }
    // 无纪念日且无地点/故事纯空态：优雅收起右栏，不硬编码恋爱/占位文案
    return null;
  }

  /// 将纪念日标题与倒数数字拆行返回，确保长纪念日名称绝不挤截尾部 `'N 天'`。
  static ({String titleLine, String countdownLine})? _splitEditorialAnniversary(
    ResolvedAnniversary? ann,
  ) {
    if (ann == null) return null;
    final String title = ann.item.title.trim();
    if (title.isEmpty) return null;
    if (ann.daysUntil == 0) {
      return (titleLine: title, countdownLine: '就在今天');
    }
    if (ann.daysUntil > 0) {
      return (titleLine: '距$title', countdownLine: '还有 ${ann.daysUntil} 天');
    }
    return (titleLine: title, countdownLine: '已过 ${-ann.daysUntil} 天');
  }
}

class _EditorialSideCopy {
  const _EditorialSideCopy({
    required this.kicker,
    required this.headline,
    required this.subline,
    this.countdownLine,
  });

  final String kicker;
  final String headline;
  final String? countdownLine;
  final String subline;
}

class _EditorialHairlineRule extends StatelessWidget {
  const _EditorialHairlineRule({
    required this.height,
    required this.opacity,
    required this.color,
  });

  final double height;
  final double opacity;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 0.9,
      height: height,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            color.withValues(alpha: 0.14 * opacity),
            color.withValues(alpha: 0.56 * opacity),
            color.withValues(alpha: 0.14 * opacity),
          ],
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Color.fromRGBO(0, 0, 0, 0.56 * opacity),
            blurRadius: 4.0,
            spreadRadius: 0.4,
          ),
        ],
      ),
    );
  }
}
