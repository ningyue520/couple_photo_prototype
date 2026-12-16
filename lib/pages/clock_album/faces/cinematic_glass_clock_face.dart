import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../theme/theme_typography.dart';
import '../clock_album_models.dart';
import '../system_second_clock_controller.dart';

/// 表盘 2：电影级超大通透无框数字时钟（零卡片底框 + 超大通透 `HH : MM` + 基线主题强调色 `:SS`）。
///
/// 性能与防挂死保障：
/// - 分别监听 [controller.hourNotifier]、[controller.minuteNotifier]、
///   [controller.secondNotifier]、[controller.dateSnapshotNotifier]；
/// - 呼吸冒号收缩为整秒 `200ms` 短脉冲微闪（LTPO 120Hz 活跃占空比从 90% 压降至 20%），
///   关秒、减弱动态或夜间护眼时段自动切换为 0 Ticker 静态柔光（无 `Opacity` 离屏层）；
/// - `reduceMotion` 开启时 `:SS` 直接静态瞬切，0 动画、0 `OpacityLayer`。
class CinematicGlassClockFace extends StatelessWidget {
  const CinematicGlassClockFace({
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

          // 1280×800 下主字号落于 168~188sp 区间；紧凑屏与高字体缩放下按宽高双约束防溢出。
          final double baseWidth = displayContext.showSeconds ? 760.0 : 620.0;
          const double baseHeight = 292.0;
          final double fitW = ((availW - 32.0).clamp(240.0, 2400.0)) / baseWidth;
          final double fitH = ((availH - 24.0).clamp(160.0, 1600.0)) / baseHeight;
          final double targetScale = (availH / 800.0).clamp(0.54, 1.12);
          final double scale = math
              .min(math.min(fitW, fitH), targetScale)
              .clamp(0.45, 1.12);

          final double mainFontSize = (176.0 * scale).clamp(64.0, 192.0);
          final double secFontSize = mainFontSize * 0.36;
          final double dateFontSize = (19.0 * scale).clamp(11.5, 22.0);
          final double footerFontSize = (16.5 * scale).clamp(11.0, 19.0);

          // 近距深色接触影 + 远距柔光影，确保纯白雪景/过曝天空下依然锐利可读
          final List<Shadow> heroShadows = <Shadow>[
            Shadow(
              offset: Offset(0, 1.5 * scale),
              blurRadius: 4.0 * scale,
              color: Color.fromRGBO(0, 0, 0, 0.62 * contentOpacity),
            ),
            Shadow(
              offset: Offset(0, 6.0 * scale),
              blurRadius: 22.0 * scale,
              color: Color.fromRGBO(0, 0, 0, 0.38 * contentOpacity),
            ),
          ];

          final List<Shadow> metaShadows = <Shadow>[
            Shadow(
              offset: Offset(0, 1.0 * scale),
              blurRadius: 3.5 * scale,
              color: Color.fromRGBO(0, 0, 0, 0.64 * contentOpacity),
            ),
            Shadow(
              offset: Offset(0, 2.0 * scale),
              blurRadius: 10.0 * scale,
              color: Color.fromRGBO(0, 0, 0, 0.42 * contentOpacity),
            ),
          ];

          final _CinematicFooterInfo? footer = _resolveFooter(displayContext);

          return Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 16.0 * scale,
              vertical: 8.0 * scale,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                // 上方纯净日期行：M月d日 · 星期X · 农历XX
                RepaintBoundary(
                  child: ValueListenableBuilder<ClockDateSnapshot>(
                    valueListenable: controller.dateSnapshotNotifier,
                    builder: (BuildContext context, ClockDateSnapshot snap, _) {
                      final String dateLine = snap.lunarText.isNotEmpty
                          ? '${snap.monthDayText}  ·  ${snap.weekdayZh}  ·  ${snap.lunarText}'
                          : '${snap.monthDayText}  ·  ${snap.weekdayZh}';
                      return Text(
                        displayContext.withAnniversary(dateLine),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: secondaryInk.withValues(
                            alpha: 0.92 * contentOpacity,
                          ),
                          fontSize: dateFontSize,
                          fontWeight: FontWeight.w400,
                          letterSpacing: 1.2 * scale,
                          height: 1.25,
                        ).copyWith(shadows: metaShadows),
                      );
                    },
                  ),
                ),
                SizedBox(height: 12.0 * scale),
                // 中央超大无框数字行：HH : MM + 基线强调色 :SS（Skia 精确基线对齐）
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: <Widget>[
                      // 小时数字
                      RepaintBoundary(
                        child: ValueListenableBuilder<int>(
                          valueListenable: controller.hourNotifier,
                          builder: (BuildContext context, int hour, _) {
                            return _CinematicDigitSlide(
                              text: hour.toString().padLeft(2, '0'),
                              reduceMotion: displayContext.reduceMotion,
                              style: ThemeTypography.displayNumeralStyle(
                                color: primaryInk.withValues(
                                  alpha: 0.98 * contentOpacity,
                                ),
                                fontSize: mainFontSize,
                                fontWeight: FontWeight.w500,
                                letterSpacing: -3.5 * scale,
                                height: 1.0,
                              ).copyWith(shadows: heroShadows),
                            );
                          },
                        ),
                      ),
                      // 整秒触发单次 200ms 短脉冲微闪冒号（关秒、减弱动态或夜间护眼时 0 tick 静态柔光）
                      RepaintBoundary(
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 10.0 * scale,
                          ),
                          child: Transform.translate(
                            offset: Offset(0, -mainFontSize * 0.06),
                            child: _SecondBreathingColon(
                              secondNotifier: controller.secondNotifier,
                              enabled:
                                  displayContext.showSeconds &&
                                  !displayContext.reduceMotion &&
                                  !displayContext.nightCareActive,
                              style: ThemeTypography.displayNumeralStyle(
                                color: primaryInk.withValues(
                                  alpha: contentOpacity,
                                ),
                                fontSize: mainFontSize * 0.92,
                                fontWeight: FontWeight.w400,
                                letterSpacing: 0.0,
                                height: 1.0,
                              ).copyWith(shadows: heroShadows),
                            ),
                          ),
                        ),
                      ),
                      // 分钟数字（单向电影翻滚上移淡切）
                      RepaintBoundary(
                        child: ValueListenableBuilder<int>(
                          valueListenable: controller.minuteNotifier,
                          builder: (BuildContext context, int minute, _) {
                            return _CinematicDigitSlide(
                              text: minute.toString().padLeft(2, '0'),
                              reduceMotion: displayContext.reduceMotion,
                              style: ThemeTypography.displayNumeralStyle(
                                color: primaryInk.withValues(
                                  alpha: 0.98 * contentOpacity,
                                ),
                                fontSize: mainFontSize,
                                fontWeight: FontWeight.w500,
                                letterSpacing: -3.5 * scale,
                                height: 1.0,
                              ).copyWith(shadows: heroShadows),
                            );
                          },
                        ),
                      ),
                      // 基线右侧强调色微缩 :SS（独立 RepaintBoundary，reduceMotion 下静态瞬切）
                      if (displayContext.showSeconds)
                        Padding(
                          padding: EdgeInsets.only(left: 12.0 * scale),
                          child: RepaintBoundary(
                            key: const Key('clock_seconds_display'),
                            child: ValueListenableBuilder<int>(
                              valueListenable: controller.secondNotifier,
                              builder: (BuildContext context, int second, _) {
                                final String formatted =
                                    ':${second.toString().padLeft(2, '0')}';
                                final TextStyle secStyle =
                                    ThemeTypography.displayNumeralStyle(
                                      color: accentInk.withValues(
                                        alpha: 0.95 * contentOpacity,
                                      ),
                                      fontSize: secFontSize,
                                      fontWeight: FontWeight.w500,
                                      letterSpacing: -0.8 * scale,
                                      height: 1.0,
                                    ).copyWith(shadows: metaShadows);
                                if (displayContext.reduceMotion) {
                                  return Text(
                                    formatted,
                                    maxLines: 1,
                                    softWrap: false,
                                    style: secStyle,
                                  );
                                }
                                return AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 120),
                                  switchInCurve: Curves.easeOut,
                                  switchOutCurve: Curves.easeIn,
                                  child: Text(
                                    formatted,
                                    key: ValueKey<String>(formatted),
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
                  ),
                ),
                // 下方纯净情感行（双人态展示爱心与相伴，单人态去爱心改中性记录文案）
                if (footer != null) ...<Widget>[
                  SizedBox(height: 14.0 * scale),
                  RepaintBoundary(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: math.max(200.0, availW - 36.0),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (footer.showHeart) ...<Widget>[
                            Icon(
                              Icons.favorite_rounded,
                              size: (14.0 * scale).clamp(10.0, 17.0),
                              color: accentInk.withValues(
                                alpha: 0.92 * contentOpacity,
                              ),
                            ),
                            SizedBox(width: 8.0 * scale),
                          ],
                          Flexible(
                            child: Text(
                              footer.text,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: ThemeTypography.editorialCaptionStyle(
                                color: secondaryInk.withValues(
                                  alpha: 0.92 * contentOpacity,
                                ),
                                fontSize: footerFontSize,
                                fontWeight: FontWeight.w400,
                                letterSpacing: 0.8 * scale,
                                height: 1.25,
                              ).copyWith(shadows: metaShadows),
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

  static _CinematicFooterInfo? _resolveFooter(ClockPhotoDisplayContext ctx) {
    final int? days = ctx.togetherDays;
    final String caption = ctx.effectiveLocationCaption;
    final String? anniversary = ctx.anniversaryCountdownLabel;

    if (days != null && days > 0) {
      final String tail = caption.isNotEmpty
          ? '  ·  $caption'
          : (anniversary != null ? '  ·  $anniversary' : '');
      final String prefix = ctx.isCouplePaired ? '已相伴' : '已记录';
      return _CinematicFooterInfo(
        showHeart: ctx.isCouplePaired,
        text: '$prefix $days 天$tail',
      );
    }
    if (anniversary != null) {
      final String tail = caption.isNotEmpty ? '  ·  $caption' : '';
      return _CinematicFooterInfo(
        showHeart: false,
        text: '$anniversary$tail',
      );
    }
    if (caption.isNotEmpty) {
      return _CinematicFooterInfo(showHeart: false, text: caption);
    }
    return null;
  }
}

class _CinematicFooterInfo {
  const _CinematicFooterInfo({required this.showHeart, required this.text});

  final bool showHeart;
  final String text;
}

/// 小时/分钟数字单向电影翻滚淡切：入场 `Offset(0, 0.14) → Offset.zero`，
/// 退场 `Offset.zero → Offset(0, -0.14)`；`reduceMotion` 开启时直接静态瞬切。
class _CinematicDigitSlide extends StatelessWidget {
  const _CinematicDigitSlide({
    required this.text,
    required this.style,
    required this.reduceMotion,
  });

  final String text;
  final TextStyle style;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    if (reduceMotion) {
      return Text(text, maxLines: 1, softWrap: false, style: style);
    }
    final ValueKey<String> activeKey = ValueKey<String>(text);
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 240),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (Widget child, Animation<double> animation) {
        final bool isIncoming = child.key == activeKey;
        final Animation<Offset> offset = Tween<Offset>(
          begin: isIncoming
              ? const Offset(0.0, 0.14)
              : const Offset(0.0, -0.14),
          end: Offset.zero,
        ).animate(animation);
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(position: offset, child: child),
        );
      },
      child: Text(
        text,
        key: activeKey,
        maxLines: 1,
        softWrap: false,
        style: style,
      ),
    );
  }
}

/// 随整秒数值变化触发单次 `200ms` 短脉冲微闪（`1.0 → 0.54 → 1.0`，LTPO 占空比 20%）的冒号；
/// 关秒、减弱动态或夜间护眼时（[enabled] 为 false）彻底解绑监听与动画（0 tick），
/// 并直接以颜色 alpha 乘数 `0.88` 渲染静态柔光，零 `Opacity` 离屏合成层。
class _SecondBreathingColon extends StatefulWidget {
  const _SecondBreathingColon({
    required this.secondNotifier,
    required this.enabled,
    required this.style,
  });

  final ValueNotifier<int> secondNotifier;
  final bool enabled;
  final TextStyle style;

  @override
  State<_SecondBreathingColon> createState() => _SecondBreathingColonState();
}

class _SecondBreathingColonState extends State<_SecondBreathingColon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacityAnim;
  late int _lastSecond;
  bool _listening = false;

  @override
  void initState() {
    super.initState();
    _lastSecond = widget.secondNotifier.value;
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
      value: 1.0,
    );
    _opacityAnim = TweenSequence<double>(<TweenSequenceItem<double>>[
      TweenSequenceItem<double>(
        tween: Tween<double>(
          begin: 1.0,
          end: 0.54,
        ).chain(CurveTween(curve: Curves.easeOutCubic)),
        weight: 45,
      ),
      TweenSequenceItem<double>(
        tween: Tween<double>(
          begin: 0.54,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeInOutCubic)),
        weight: 55,
      ),
    ]).animate(_controller);
    _syncListener();
  }

  @override
  void didUpdateWidget(covariant _SecondBreathingColon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.secondNotifier != widget.secondNotifier) {
      if (_listening) {
        oldWidget.secondNotifier.removeListener(_onSecondChanged);
        _listening = false;
      }
      _lastSecond = widget.secondNotifier.value;
    }
    _syncListener();
  }

  void _syncListener() {
    if (widget.enabled) {
      if (!_listening) {
        _lastSecond = widget.secondNotifier.value;
        widget.secondNotifier.addListener(_onSecondChanged);
        _listening = true;
      }
    } else {
      if (_listening) {
        widget.secondNotifier.removeListener(_onSecondChanged);
        _listening = false;
      }
      if (_controller.isAnimating || _controller.value != 1.0) {
        _controller.stop();
        _controller.value = 1.0;
      }
    }
  }

  void _onSecondChanged() {
    final int next = widget.secondNotifier.value;
    if (next == _lastSecond) return;
    _lastSecond = next;
    if (!widget.enabled) return;
    _controller.forward(from: 0.0);
  }

  @override
  void dispose() {
    if (_listening) {
      widget.secondNotifier.removeListener(_onSecondChanged);
      _listening = false;
    }
    _controller.dispose();
    super.dispose();
  }

  static TextStyle _applyAlphaFactor(TextStyle style, double factor) {
    final Color? baseColor = style.color;
    final List<Shadow>? baseShadows = style.shadows;
    return style.copyWith(
      color: baseColor?.withValues(alpha: baseColor.a * factor),
      shadows: baseShadows
          ?.map(
            (Shadow s) => Shadow(
              color: s.color.withValues(alpha: s.color.a * factor),
              offset: s.offset,
              blurRadius: s.blurRadius,
            ),
          )
          .toList(growable: false),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) {
      return Text(
        ':',
        maxLines: 1,
        softWrap: false,
        style: _applyAlphaFactor(widget.style, 0.88),
      );
    }
    return FadeTransition(
      opacity: _opacityAnim,
      child: Text(':', maxLines: 1, softWrap: false, style: widget.style),
    );
  }
}
