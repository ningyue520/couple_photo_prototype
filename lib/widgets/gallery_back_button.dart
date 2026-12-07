import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import 'spring_pressable.dart';

/// 全站唯一统一高定返回按钮：
/// - 外层严格保证 48×48dp 舒适点击热区；
/// - 内层 38×38dp 温润圆钮 + `Icons.arrow_back_ios_new_rounded`（16.5dp）；
/// - 内置 `SpringPressable` 轻弹性微缩反馈与触感。
class GalleryBackButton extends StatelessWidget {
  const GalleryBackButton({
    super.key,
    required this.theme,
    this.onTap,
    this.translucent = false,
    this.tooltip = '返回',
  });

  final AdaptivePhotoTheme theme;
  final VoidCallback? onTap;
  final bool translucent;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    final bool isLight = theme.isLight;
    final Color fillColor = translucent
        ? (isLight
              ? Colors.white.withValues(alpha: 0.78)
              : const Color(0x94161412))
        : (isLight ? theme.cardSurfaceBg : theme.surfaceSecondary);
    final Color borderColor = translucent
        ? (isLight
              ? theme.cardBorderColor
              : Colors.white.withValues(alpha: 0.18))
        : theme.cardBorderColor;
    final Color iconColor = translucent && !isLight
        ? Colors.white
        : theme.textPrimary;

    return Semantics(
      button: true,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: SpringPressable(
          onTap: onTap ?? () => Navigator.of(context).maybePop(),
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
                    width: translucent ? 0.6 : theme.cardBorderWidth,
                  ),
                  boxShadow: translucent || theme.shadowStrength <= 0.01
                      ? const <BoxShadow>[]
                      : <BoxShadow>[
                          BoxShadow(
                            color: theme.subtleShadowColor,
                            blurRadius: 10.0,
                            offset: const Offset(0, 3),
                          ),
                        ],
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
