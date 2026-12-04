import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';

/// V7.2 极净 Apple / Muji 浮卡相框：
/// - 纯白（或 eveningCinema 暖炭）圆角外框 + 0.6px 极淡透光发丝描边 + 细腻双层弥散投影；
/// - 保留 [animateThemeTransition]（详情长列表传 `false` 退化无状态 `Container`）与
///   [GalleryThemePack.effectiveSwitchDuration] 无障碍减少动态效果兼容；
/// - 彻底零邮戳、零插角、零齿孔、零回纹、零展签与零 ClipPath 复杂边饰。
class FramedPhotoShell extends StatelessWidget {
  const FramedPhotoShell({
    super.key,
    required this.theme,
    required this.child,
    this.footer,
    this.borderRadius,
    this.photoRadius,
    this.framePadding,
    this.frameIndexLabel,
    this.compact = false,
    this.animateThemeTransition = true,
    this.suppressShadow = false,
  });

  final AdaptivePhotoTheme theme;
  final Widget child;
  final Widget? footer;
  final double? borderRadius;
  final double? photoRadius;
  final EdgeInsetsGeometry? framePadding;
  final String? frameIndexLabel;
  final bool compact;
  final bool animateThemeTransition;
  final bool suppressShadow;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final Duration switchDuration = pack.effectiveSwitchDuration(context);

    final double defaultOuterRadius = compact
        ? (pack.cardRadius * 0.78).clamp(10.0, 18.0)
        : pack.cardRadius;
    final double defaultInnerRadius = compact
        ? (pack.photoRadius * 0.78).clamp(6.0, 12.0)
        : pack.photoRadius;
    final double outerRadius = borderRadius ?? defaultOuterRadius;
    final double innerRadius = photoRadius ?? defaultInnerRadius;
    final double defaultPad = compact ? 7.0 : 10.0;
    final EdgeInsetsGeometry effectivePadding = framePadding ??
        EdgeInsets.fromLTRB(
          defaultPad,
          defaultPad,
          defaultPad,
          footer != null ? 0.0 : defaultPad,
        );

    Widget buildClippedInner(double currentInnerRadius) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(currentInnerRadius),
        child: child,
      );
    }

    final Widget photoWindow =
        animateThemeTransition && switchDuration > Duration.zero
            ? TweenAnimationBuilder<double>(
                tween: Tween<double>(end: innerRadius),
                duration: switchDuration,
                curve: pack.switchCurve,
                builder: (context, animatedRadius, _) =>
                    buildClippedInner(animatedRadius),
              )
            : buildClippedInner(innerRadius);

    final Widget bodyContent = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(padding: effectivePadding, child: photoWindow),
        ?footer,
      ],
    );

    final BoxDecoration shellDecoration = BoxDecoration(
      borderRadius: BorderRadius.circular(outerRadius),
      color: theme.paperFrameBg,
      border: Border.all(
        color: theme.cardBorderColor,
        width: pack.cardBorderWidth,
      ),
      boxShadow: _resolveShadows(pack),
    );

    if (!animateThemeTransition || switchDuration == Duration.zero) {
      return Container(
        decoration: shellDecoration,
        child: bodyContent,
      );
    }

    return AnimatedContainer(
      duration: switchDuration,
      curve: pack.switchCurve,
      decoration: shellDecoration,
      child: bodyContent,
    );
  }

  List<BoxShadow> _resolveShadows(GalleryThemePack pack) {
    if (suppressShadow ||
        pack.usesHardEditorialOutline ||
        pack.shadowStrength <= 0.01) {
      return const <BoxShadow>[];
    }
    final double s = pack.shadowStrength;
    final Color shadowInk =
        theme.isLight ? const Color(0xFF2F2A26) : const Color(0xFF0E0D0C);
    return <BoxShadow>[
      // 第一层：小半径贴底接触影
      BoxShadow(
        color: shadowInk.withValues(
          alpha: (theme.isLight ? (compact ? 0.055 : 0.07) : 0.24) * s,
        ),
        blurRadius: compact ? 6 : 10,
        spreadRadius: -1,
        offset: Offset(0, compact ? 2 : 3.5),
      ),
      // 第二层：大半径极低透明度环境漫射影
      BoxShadow(
        color: shadowInk.withValues(
          alpha: (theme.isLight ? (compact ? 0.045 : 0.065) : 0.20) * s,
        ),
        blurRadius: compact ? 16 : 28,
        spreadRadius: -2,
        offset: Offset(0, compact ? 6 : 12),
      ),
    ];
  }
}
