import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import 'spring_pressable.dart';

/// 全站唯一统一高定返回按钮：
/// - 外层严格保证 48×48dp 舒适点击热区；
/// - 内层 38×38dp 温润圆钮 + `Icons.arrow_back_ios_new_rounded`（16.5dp）；
/// - 内置 `SpringPressable` 轻弹性微缩反馈与触感；
/// - 契约 G：`enabled == false` 时真禁用不再隐式触发 `maybePop()`，默认返回带 `isCurrent` 守卫。
class GalleryBackButton extends StatelessWidget {
  const GalleryBackButton({
    super.key,
    required this.theme,
    this.onTap,
    this.enabled = true,
    this.translucent = false,
    this.tooltip = '返回',
  });

  final AdaptivePhotoTheme theme;
  final VoidCallback? onTap;
  final bool enabled;
  final bool translucent;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final bool isLight = theme.isLight;
    final Color fillColor = translucent
        ? (isLight
              ? Colors.white.withValues(alpha: enabled ? 0.84 : 0.48)
              : Color(enabled ? 0x94161412 : 0x52161412))
        : (isLight ? theme.cardSurfaceBg : theme.surfaceSecondary).withValues(
            alpha: enabled ? 1.0 : 0.56,
          );
    final Color borderColor = translucent
        ? (isLight
              ? theme.textPrimary.withValues(alpha: enabled ? 0.16 : 0.08)
              : Colors.white.withValues(alpha: enabled ? 0.20 : 0.10))
        : theme.cardBorderColor;
    final Color baseIconColor = translucent && !isLight
        ? Colors.white
        : theme.textPrimary;
    final Color iconColor = enabled
        ? baseIconColor
        : baseIconColor.withValues(alpha: 0.42);

    final VoidCallback? resolvedTap = !enabled
        ? null
        : (onTap ??
              () {
                if (ModalRoute.of(context)?.isCurrent != true) return;
                Navigator.of(context).maybePop();
              });

    final List<BoxShadow> shadows = theme.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : (translucent
              ? (isLight
                    ? <BoxShadow>[
                        BoxShadow(
                          color: theme.pack.opticalShadowInk.withValues(
                            alpha: 0.08,
                          ),
                          blurRadius: 8.0,
                          offset: const Offset(0, 2),
                        ),
                      ]
                    : const <BoxShadow>[])
              : <BoxShadow>[
                  BoxShadow(
                    color: theme.subtleShadowColor,
                    blurRadius: 10.0,
                    offset: const Offset(0, 3),
                  ),
                ]);

    return Semantics(
      button: true,
      enabled: enabled,
      excludeSemantics: true,
      label: tooltip,
      onTap: resolvedTap,
      child: Tooltip(
        message: tooltip,
        child: SpringPressable(
          onTap: resolvedTap,
          borderRadius: 24.0,
          rippleColor: theme.accent,
          child: SizedBox(
            width: 48.0,
            height: 48.0,
            child: Center(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: fillColor,
                  border: Border.all(
                    color: borderColor,
                    width: translucent ? 0.65 : theme.cardBorderWidth,
                  ),
                  boxShadow: shadows,
                ),
                child: SizedBox(
                  width: 38.0,
                  height: 38.0,
                  child: Center(
                    child: Icon(
                      Icons.arrow_back_ios_new_rounded,
                      size: 16.5,
                      color: iconColor,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
