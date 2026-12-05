import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';

/// V7.0 随主题暖纸/暗房开场仪式（约 1.3s，轻点即刻进入画廊）：
/// 极简双相框线缓缓合拢定格，端正宋体书名与双人副标柔和显影。
class IntroRitualOverlay extends StatefulWidget {
  const IntroRitualOverlay({
    super.key,
    required this.coupleLabel,
    required this.onFinished,
    this.theme,
  });

  final String coupleLabel;
  final VoidCallback onFinished;
  final AdaptivePhotoTheme? theme;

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

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _finish,
      child: FadeTransition(
        opacity: _overallOpacityAnim,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final t = _controller.value;
            final mergeT =
                Curves.easeOutCubic.transform((t / 0.52).clamp(0.0, 1.0));
            final textT =
                Curves.easeOutCubic.transform(((t - 0.14) / 0.44).clamp(0.0, 1.0));
            final frameInset = (1.0 - mergeT) * 18.0;

            return Container(
              color: activeTheme.canvasBase,
              alignment: Alignment.center,
              child: Stack(
                alignment: Alignment.center,
                children: <Widget>[
                  Container(
                    width: 240,
                    height: 240,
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
                  ),
                  Transform.scale(
                    scale: 0.94 + 0.06 * mergeT,
                    child: Container(
                      width: 232 + frameInset,
                      height: 292 + frameInset,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(activeTheme.cardRadius),
                        color: activeTheme.paperFrameBg.withValues(alpha: 0.88),
                        border: Border.all(
                          color: activeTheme.accent.withValues(alpha: 0.34),
                          width: 0.9,
                        ),
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: activeTheme.subtleShadowColor,
                            blurRadius: 28,
                            offset: const Offset(0, 12),
                          ),
                        ],
                      ),
                      padding: const EdgeInsets.all(14),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(
                            (activeTheme.photoRadius).clamp(6.0, 18.0),
                          ),
                          border: Border.all(
                            color: activeTheme.cardBorderColor,
                            width: 0.8,
                          ),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            SizedBox(
                              width: 96,
                              height: 36,
                              child: Stack(
                                alignment: Alignment.center,
                                children: <Widget>[
                                  Transform.translate(
                                    offset: Offset(
                                      -11 - (1.0 - mergeT) * 18.0,
                                      0,
                                    ),
                                    child: _RitualChip(
                                      label: initials.$1,
                                      fill: activeTheme.paperFrameBg,
                                      borderColor: activeTheme.accent,
                                      textColor: activeTheme.accent,
                                    ),
                                  ),
                                  Transform.translate(
                                    offset: Offset(
                                      11 + (1.0 - mergeT) * 18.0,
                                      0,
                                    ),
                                    child: _RitualChip(
                                      label: initials.$2,
                                      fill: activeTheme.accent,
                                      borderColor: activeTheme.paperFrameBg,
                                      textColor: activeTheme.onAccent,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 18),
                            FadeTransition(
                              opacity: _textOpacityAnim,
                              child: Transform.translate(
                                offset: Offset(0, (1.0 - textT) * 8),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      '与你同框',
                                      style: ThemeTypography.titleStyle(
                                        color: activeTheme.textPrimary,
                                        fontSize: 26,
                                        letterSpacing: 3.2,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      '只属于两个人的光影画册',
                                      textAlign: TextAlign.center,
                                      style: ThemeTypography.metaStyle(
                                        color: activeTheme.textSecondary,
                                        fontSize: 12,
                                        letterSpacing: 1.0,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  (String, String) _extractInitials(String label) {
    final parts = label
        .split('&')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (parts.length >= 2) {
      return (parts[0].characters.last, parts[1].characters.last);
    }
    return ('你', '我');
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
