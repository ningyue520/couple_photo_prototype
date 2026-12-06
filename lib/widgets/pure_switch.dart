import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// 阳光桌面全站统一极净柔和滑块开关：
/// - 浅色主题下采用柔和浅暖灰未选轨道 + 纯白圆形滑块 + 极淡发丝描边，彻底告别生硬死黑轨道；
/// - 暗色主题下采用柔和暖炭轨道 + 浅奶白滑块，选中态统一消费 `theme.accent` 与 `theme.onAccent`；
/// - 底层保持标准 [Switch] 与透传 `switchKey`，100% 兼容既有无障碍语义与测试查找。
class PureSwitch extends StatelessWidget {
  const PureSwitch({
    super.key,
    this.switchKey,
    required this.value,
    required this.theme,
    required this.onChanged,
    this.semanticLabel,
  });

  final Key? switchKey;
  final bool value;
  final AdaptivePhotoTheme theme;
  final ValueChanged<bool>? onChanged;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final inactiveTrack = theme.isLight
        ? Color.alphaBlend(
            theme.textPrimary.withValues(alpha: 0.14),
            theme.paperFrameBg,
          )
        : Color.alphaBlend(
            theme.textPrimary.withValues(alpha: 0.20),
            theme.cardSurfaceBg,
          );
    final inactiveThumb = theme.isLight ? theme.paperFrameBg : theme.textPrimary;
    final outlineColor = value
        ? Colors.transparent
        : theme.cardBorderColor.withValues(alpha: theme.isLight ? 0.72 : 0.45);

    final Widget switchWidget = Switch(
      key: switchKey,
      value: value,
      activeTrackColor: theme.accent,
      activeThumbColor: theme.onAccent,
      inactiveTrackColor: inactiveTrack,
      inactiveThumbColor: inactiveThumb,
      trackOutlineColor: WidgetStatePropertyAll<Color>(outlineColor),
      trackOutlineWidth: const WidgetStatePropertyAll<double>(0.8),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      onChanged: onChanged,
    );
    if (semanticLabel == null || semanticLabel!.trim().isEmpty) {
      return switchWidget;
    }
    return Semantics(
      label: semanticLabel,
      toggled: value,
      child: switchWidget,
    );
  }
}
