import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/couple_label_parser.dart';
import 'optical_surface_card.dart';

/// V7.0 随主题暖纸/暗房开场仪式（约 1.3s，轻点即刻进入画廊）：
/// 极简双相框线缓缓合拢定格，端正宋体书名与适配单/双人态的副标柔和显影。
class IntroRitualOverlay extends StatefulWidget {
  const IntroRitualOverlay({
    super.key,
    required this.coupleLabel,
    required this.onFinished,
    this.theme,
    this.isPaired = false,
  });

  final String coupleLabel;
  final VoidCallback onFinished;
  final AdaptivePhotoTheme? theme;
  final bool isPaired;

  @override
  State<IntroRitualOverlay> createState() => _IntroRitualOverlayState();
}

class _IntroRitualOverlayState extends State<IntroRitualOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _overallOpacityAnim;
  late final Animation<double> _textOpacityAnim;
  bool _completed = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1350),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          _finish();
        }
      });
    _overallOpacityAnim = Tween<double>(begin: 1.0, end: 0.0)
        .chain(
          CurveTween(curve: const Interval(0.74, 1.0, curve: Curves.easeInOut)),
        )
        .animate(_controller);
    _textOpacityAnim = Tween<double>(begin: 0.0, end: 1.0)
        .chain(
          CurveTween(
            curve: const Interval(0.14, 0.58, curve: Curves.easeOutCubic),
          ),
        )
        .animate(_controller);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      if (MediaQuery.disableAnimationsOf(context)) {
        _finish();
      } else {
        _controller.forward();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_completed && MediaQuery.disableAnimationsOf(context)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _finish();
        }
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _finish() {
    if (_completed) {
      return;
    }
    _completed = true;
    widget.onFinished();
  }

  @override
  Widget build(BuildContext context) {
    final activeTheme = widget.theme ?? AdaptivePhotoTheme.fallbackLight;
    final initials = _extractInitials(widget.coupleLabel);
    final bool showDualChips = widget.isPaired;
    final String soloMonogram = CoupleLabelParser.monogramOf(
      CoupleLabelParser.soloNameOf(widget.coupleLabel),
    );

    final Size screenSize = MediaQuery.sizeOf(context);
    final double h = screenSize.height;
    final double w = screenSize.width;
    final double safeMaxH = math.max(120.0, h - 28.0);
    final double frameHeight = math.min(safeMaxH, math.min(h * 0.62, 292.0));
    final double heightScale = (frameHeight / 292.0).clamp(0.55, 1.0);
    final double frameWidth = math.min(
      math.max(168.0, w - 36.0),
      232.0 * heightScale,
    );
    final bool isCompact = frameHeight < 250.0;
    final double glowDiameter = math.min(240.0, frameHeight * 0.96);
    final double cardHorizontalPadding = isCompact ? 14.0 : 18.0;
    final double cardVerticalPadding = isCompact ? 12.0 : 18.0;
    final double textMaxWidth = math.max(
      120.0,
      frameWidth - cardHorizontalPadding * 2,
    );

    final Widget ambientHalo = Container(
      width: glowDiameter,
      height: glowDiameter,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: <Color>[
            activeTheme.accent.withValues(
              alpha: activeTheme.isLight ? 0.14 : 0.22,
            ),
            activeTheme.secondaryAccent.withValues(
              alpha: activeTheme.isLight ? 0.08 : 0.12,
            ),
            Colors.transparent,
          ],
        ),
      ),
    );

    final Widget titleBlock = Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          '与你同框',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: ThemeTypography.titleStyle(
            color: activeTheme.textPrimary,
            fontSize: isCompact ? 22 : 26,
            letterSpacing: isCompact ? 2.4 : 3.2,
          ),
        ),
        SizedBox(height: isCompact ? 6 : 8),
        Text(
          showDualChips ? '只属于两个人的光影画册' : '珍藏此刻的光影画册',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: ThemeTypography.metaStyle(
            color: activeTheme.textSecondary,
            fontSize: isCompact ? 11.5 : 12,
            letterSpacing: 1.0,
          ),
        ),
      ],
    );

    final Widget leftChip = _RitualChip(
      label: initials.$1,
      fill: activeTheme.paperFrameBg,
      borderColor: activeTheme.accent,
      textColor: activeTheme.accent,
    );
    final Widget rightChip = _RitualChip(
      label: initials.$2,
      fill: activeTheme.accent,
      borderColor: activeTheme.paperFrameBg,
      textColor: activeTheme.onAccent,
    );
    final Widget soloChip = _RitualChip(
      label: soloMonogram,
      fill: activeTheme.accent,
      borderColor: activeTheme.paperFrameBg,
      textColor: activeTheme.onAccent,
    );

    final Widget emblemAnimated = AnimatedBuilder(
      animation: _controller,
      child: showDualChips ? null : soloChip,
      builder: (context, cachedSoloChip) {
        final double mergeT = Curves.easeOutCubic.transform(
          (_controller.value / 0.52).clamp(0.0, 1.0),
        );
        if (showDualChips) {
          return Stack(
            alignment: Alignment.center,
            children: <Widget>[
              Transform.translate(
                offset: Offset(-11 - (1.0 - mergeT) * 18.0, 0),
                child: leftChip,
              ),
              Transform.translate(
                offset: Offset(11 + (1.0 - mergeT) * 18.0, 0),
                child: rightChip,
              ),
            ],
          );
        }
        return Center(
          child: Transform.scale(
            scale: 0.88 + 0.12 * mergeT,
            child: cachedSoloChip,
          ),
        );
      },
    );

    final Widget textAnimated = FadeTransition(
      opacity: _textOpacityAnim,
      child: AnimatedBuilder(
        animation: _controller,
        child: titleBlock,
        builder: (context, cachedTitleBlock) {
          final double textT = Curves.easeOutCubic.transform(
            ((_controller.value - 0.14) / 0.44).clamp(0.0, 1.0),
          );
          return Transform.translate(
            offset: Offset(0, (1.0 - textT) * 8.0),
            child: cachedTitleBlock,
          );
        },
      ),
    );

    final Widget staticCard = Container(
      width: frameWidth,
      height: frameHeight,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(activeTheme.cardRadius),
        color: activeTheme.paperFrameBg.withValues(alpha: 0.92),
        border: Border.all(
          color: activeTheme.cardBorderColor,
          width: 0.65,
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: activeTheme.subtleShadowColor,
            blurRadius: 28,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: OpticalRimOverlay(
        theme: activeTheme,
        borderRadius: activeTheme.cardRadius,
        strokeWidth: 0.7,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: cardHorizontalPadding,
            vertical: cardVerticalPadding,
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: textMaxWidth),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  SizedBox(
                    width: 96,
                    height: 36,
                    child: emblemAnimated,
                  ),
                  SizedBox(height: isCompact ? 12 : 18),
                  textAnimated,
                ],
              ),
            ),
          ),
        ),
      ),
    );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _finish,
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.25,
        child: FadeTransition(
          opacity: _overallOpacityAnim,
          child: ColoredBox(
            color: activeTheme.canvasBase,
            child: Center(
              child: Stack(
                alignment: Alignment.center,
                children: <Widget>[
                  RepaintBoundary(child: ambientHalo),
                  RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: _controller,
                      child: staticCard,
                      builder: (context, cachedCard) {
                        final double mergeT = Curves.easeOutCubic.transform(
                          (_controller.value / 0.52).clamp(0.0, 1.0),
                        );
                        final double cardScale = 1.04 - 0.04 * mergeT;
                        return Transform.scale(
                          scale: cardScale,
                          child: cachedCard,
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  (String, String) _extractInitials(String label) {
    final parsed = CoupleLabelParser.parse(label);
    return (
      CoupleLabelParser.monogramOf(parsed.selfName),
      CoupleLabelParser.monogramOf(
        parsed.partnerName,
        fallback: CoupleLabelParser.defaultPartnerName,
      ),
    );
  }
}

class _RitualChip extends StatelessWidget {
  const _RitualChip({
    required this.label,
    required this.fill,
    required this.borderColor,
    required this.textColor,
  });

  final String label;
  final Color fill;
  final Color borderColor;
  final Color textColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: fill,
        shape: BoxShape.circle,
        border: Border.all(
          color: borderColor.withValues(alpha: 0.78),
          width: 1.2,
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        label,
        style: ThemeTypography.bodyStyle(
          color: textColor,
          fontSize: 14,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}
