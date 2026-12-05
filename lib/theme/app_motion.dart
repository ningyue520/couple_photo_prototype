import 'package:material_ui/material_ui.dart';

/// 《与你同框》V6.0 统一动效规范与物理弹簧原语。
class AppMotion {
  AppMotion._();

  /// 读取系统无障碍「减少动态效果」开关。
  static bool reduceMotionOf(BuildContext context) =>
      MediaQuery.disableAnimationsOf(context);

  // 1. 瞬态触控反馈
  static const Duration pressDown = Duration(milliseconds: 90);
  static const SpringDescription pressSpring = SpringDescription(
    mass: 1.0,
    stiffness: 420.0,
    damping: 28.0,
  );

  // 2. 高频切换（分类、叠牌、弹窗、主题昼夜过渡）
  static const Duration quickSwitch = Duration(milliseconds: 260);
  static const Duration themeTransition = Duration(milliseconds: 280);
  static const Duration cardSwap = Duration(milliseconds: 380);
  static const Curve switchCurve = Curves.easeOutCubic;
  static const Curve themeTransitionCurve = Curves.easeInOutCubic;
  static const Curve swapCurve = Cubic(0.22, 1.0, 0.36, 1.0);

  // 3. 空间转场（大图开合、3D 翻面、手势弹簧）
  static const Duration zoomForward = Duration(milliseconds: 300);
  static const Duration zoomReverse = Duration(milliseconds: 280);
  static const Duration flipDuration = Duration(milliseconds: 340);
  static const SpringDescription pullBackSpring = SpringDescription(
    mass: 1.0,
    stiffness: 360.0,
    damping: 28.0,
  );
  static const SpringDescription flipSnapSpring = SpringDescription(
    mass: 1.0,
    stiffness: 340.0,
    damping: 26.0,
  );

  // 4. 剧场慢镜
  static const Duration theaterSlide = Duration(milliseconds: 4000);

  // 减弱动态效果兜底淡入淡出
  static const Duration reducedMotionFade = Duration(milliseconds: 120);
}
