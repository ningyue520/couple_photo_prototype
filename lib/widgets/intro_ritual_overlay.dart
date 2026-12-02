import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// 1.2s 深丝绒流光开场仪式：两枚香槟玫瑰微光徽标汇合，溶解透出无框巨幅海报（轻点跳过）。
class IntroRitualOverlay extends StatefulWidget {
  const IntroRitualOverlay({
    super.key,
    required this.coupleLabel,
    required this.onFinished,
  });

  final String coupleLabel;
  final VoidCallback onFinished;

  @override
  State<IntroRitualOverlay> createState() => _IntroRitualOverlayState();
}

class _IntroRitualOverlayState extends State<IntroRitualOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _completed = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          _finish();
        }
      });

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
    final initials = _extractInitials(widget.coupleLabel);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _finish,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = _controller.value;
          final mergeT =
              Curves.easeOutCubic.transform((t / 0.55).clamp(0.0, 1.0));
          final textT =
              Curves.easeOut.transform(((t - 0.16) / 0.44).clamp(0.0, 1.0));
          final fadeOutT =
              Curves.easeInOut.transform(((t - 0.72) / 0.28).clamp(0.0, 1.0));
          final overallOpacity = (1.0 - fadeOutT).clamp(0.0, 1.0);
          final gap = (1.0 - mergeT) * 30.0;

          return Opacity(
            opacity: overallOpacity,
            child: Container(
              color: AppTheme.pageBg,
              alignment: Alignment.center,
              child: Stack(
                alignment: Alignment.center,
                children: <Widget>[
                  Transform.scale(
                    scale: 0.75 + mergeT * 0.75,
                    child: Container(
                      width: 260,
                      height: 260,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                          colors: <Color>[
                            AppTheme.accentRose.withValues(alpha: 0.36),
                            AppTheme.accentGold.withValues(alpha: 0.22),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      SizedBox(
                        width: 120,
                        height: 44,
                        child: Stack(
                          alignment: Alignment.center,
                          children: <Widget>[
                            Transform.translate(
                              offset: Offset(-10 - gap, 0),
                              child: _RitualCircle(
                                label: initials.$1,
                                fill: const Color(0xFF33262E),
                                borderColor: AppTheme.accentGold,
                                textColor: AppTheme.accentGold,
                              ),
                            ),
                            Transform.translate(
                              offset: Offset(10 + gap, 0),
                              child: _RitualCircle(
                                label: initials.$2,
                                fill: AppTheme.accentRose,
                                borderColor: AppTheme.textPrimary,
                                textColor: AppTheme.onAccent,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                      Opacity(
                        opacity: textT,
                        child: Transform.translate(
                          offset: Offset(0, (1.0 - textT) * 10),
                          child: Column(
                            children: <Widget>[
                              Text(
                                '与你同框',
                                style: AppTheme.albumTitleStyle.copyWith(
                                  fontSize: 28,
                                  letterSpacing: 3.6,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                '只属于两个人的光影画册',
                                style: AppTheme.secondaryMetaStyle.copyWith(
                                  letterSpacing: 1.4,
                                  color: AppTheme.accentGold.withValues(
                                    alpha: 0.85,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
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
    return ('满', '泽');
  }
}

class _RitualCircle extends StatelessWidget {
  const _RitualCircle({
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
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: fill,
        shape: BoxShape.circle,
        border: Border.all(
          color: borderColor.withValues(alpha: 0.72),
          width: 1.5,
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: AppTheme.accentGold.withValues(alpha: 0.20),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      alignment: Alignment.center,
      child: Text(
        label,
        style: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w500,
          color: textColor,
        ),
      ),
    );
  }
}
