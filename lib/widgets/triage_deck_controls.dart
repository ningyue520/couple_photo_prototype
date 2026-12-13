import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../widgets/spring_pressable.dart';

/// 统一三套挑图工作台手势意图的标准枚举。
enum TriageSwipeIntent { keep, discard, superLike }

/// V12.0 U-07：统一挑图手势阈值、倾斜角度与临界弹簧阻尼参数。
abstract final class TriageSwipePhysics {
  static const double horizontalThreshold = 82.0;
  static const double verticalThreshold = 74.0;
  static const double velocityThreshold = 620.0;

  static const SpringDescription cardReturnSpring = SpringDescription(
    mass: 1.0,
    stiffness: 340.0,
    damping: 26.0,
  );

  /// 统一评估松手位移与瞬时速度对应的挑图决策（上滑超爱优先于左右斜向漂移）。
  static TriageSwipeIntent? evaluateSwipeIntent({
    required Offset offset,
    required Offset velocity,
  }) {
    final bool swipeUpSuper =
        (offset.dy < -verticalThreshold &&
            offset.dy.abs() >= offset.dx.abs() * 0.85) ||
        (velocity.dy < -velocityThreshold &&
            velocity.dy.abs() >= velocity.dx.abs());
    if (swipeUpSuper) return TriageSwipeIntent.superLike;
    if (offset.dx > horizontalThreshold || velocity.dx > velocityThreshold) {
      return TriageSwipeIntent.keep;
    }
    if (offset.dx < -horizontalThreshold || velocity.dx < -velocityThreshold) {
      return TriageSwipeIntent.discard;
    }
    return null;
  }
}

/// 挑图工作台通用「一键撤回上一张」轻量胶囊按钮（热区严格 `>= 44dp`）。
class TriageUndoPillButton extends StatelessWidget {
  const TriageUndoPillButton({
    super.key,
    required this.buttonKey,
    required this.theme,
    required this.enabled,
    this.label = '撤回',
    this.compact = false,
    this.onTap,
  });

  final Key buttonKey;
  final AdaptivePhotoTheme theme;
  final bool enabled;
  final String label;
  final bool compact;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: enabled,
      excludeSemantics: true,
      label: enabled ? label : '$label（暂无可撤回操作）',
      child: Opacity(
        opacity: enabled ? 1.0 : 0.36,
        child: SpringPressable(
          key: buttonKey,
          onTap: enabled ? onTap : null,
          borderRadius: 999,
          pressedScale: 0.96,
          rippleColor: theme.accent,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44.0, minHeight: 44.0),
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 10.0 : 12.0,
                vertical: compact ? 7.0 : 8.5,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: theme.surfaceSecondary,
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(
                    Icons.undo_rounded,
                    size: 16.5,
                    color: enabled ? theme.accent : theme.textSecondary,
                  ),
                  if (!compact) ...<Widget>[
                    const SizedBox(width: 4),
                    Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: theme.textPrimary,
                        fontSize: 12.0,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
