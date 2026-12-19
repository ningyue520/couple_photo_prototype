import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

/// 情侣矢量姿势线稿 6 大高频拍摄场景。
enum CouplePoseCategory {
  seasideBack('海边背影'),
  handHolding('牵手侧影'),
  streetGlance('街头回眸'),
  shoulderSelfie('靠肩自拍'),
  airHeart('隔空比心'),
  cafeFacing('咖啡馆对坐');

  const CouplePoseCategory(this.label);
  final String label;
}

/// 单个矢量人像骨架节点定义（全部采用归一化 `0.0–1.0` 坐标系，适配任意屏幕比例）。
@immutable
class PoseFigureSpec {
  const PoseFigureSpec({
    required this.headCenter,
    required this.headRadius,
    required this.neck,
    required this.leftShoulder,
    required this.rightShoulder,
    required this.waist,
    required this.leftElbow,
    required this.leftHand,
    required this.rightElbow,
    required this.rightHand,
    this.leftHip,
    this.rightHip,
    this.leftFoot,
    this.rightFoot,
    this.torsoCurveOffset = 0.0,
  });

  final Offset headCenter;
  final double headRadius;
  final Offset neck;
  final Offset leftShoulder;
  final Offset rightShoulder;
  final Offset waist;
  final Offset leftElbow;
  final Offset leftHand;
  final Offset rightElbow;
  final Offset rightHand;
  final Offset? leftHip;
  final Offset? rightHip;
  final Offset? leftFoot;
  final Offset? rightFoot;
  final double torsoCurveOffset;
}

/// 辅助构图装饰元素（如地平线、海浪线、心形、咖啡杯、雨伞、书本等极简细线）。
enum PosePropKind {
  none,
  horizon,
  heart,
  umbrella,
  cafeTable,
  book,
  flower,
  fistSpark,
}

/// 单套纯矢量情侣姿势引导（0 字节图片资源增量）。
@immutable
class CouplePoseGuide {
  const CouplePoseGuide({
    required this.id,
    required this.name,
    required this.category,
    required this.tip,
    required this.figures,
    this.prop = PosePropKind.none,
    this.propAnchor = const Offset(0.5, 0.5),
  });

  final String id;
  final String name;
  final CouplePoseCategory category;
  final String tip;
  final List<PoseFigureSpec> figures;
  final PosePropKind prop;
  final Offset propAnchor;
}

/// 24 套极简高审美纯矢量情侣姿势线稿库（6 大场景 × 4 套）。
const List<CouplePoseGuide> kCouplePoseGuides = <CouplePoseGuide>[
  // ==================== 1. 海边背影 (4) ====================
  CouplePoseGuide(
    id: 'sea_01',
    name: '并肩望海',
    category: CouplePoseCategory.seasideBack,
    tip: '地平线压在画面上三分之一，两人自然肩并肩留白看海',
    prop: PosePropKind.horizon,
    propAnchor: Offset(0.5, 0.34),
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.41, 0.42),
        headRadius: 0.048,
        neck: Offset(0.41, 0.48),
        leftShoulder: Offset(0.34, 0.52),
        rightShoulder: Offset(0.48, 0.52),
        waist: Offset(0.41, 0.69),
        leftElbow: Offset(0.31, 0.63),
        leftHand: Offset(0.32, 0.74),
        rightElbow: Offset(0.50, 0.62),
        rightHand: Offset(0.49, 0.72),
        leftHip: Offset(0.37, 0.71),
        rightHip: Offset(0.45, 0.71),
        leftFoot: Offset(0.36, 0.90),
        rightFoot: Offset(0.44, 0.90),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.58, 0.45),
        headRadius: 0.044,
        neck: Offset(0.58, 0.505),
        leftShoulder: Offset(0.52, 0.54),
        rightShoulder: Offset(0.64, 0.54),
        waist: Offset(0.58, 0.70),
        leftElbow: Offset(0.50, 0.63),
        leftHand: Offset(0.50, 0.72),
        rightElbow: Offset(0.67, 0.64),
        rightHand: Offset(0.66, 0.74),
        leftHip: Offset(0.54, 0.72),
        rightHip: Offset(0.62, 0.72),
        leftFoot: Offset(0.55, 0.90),
        rightFoot: Offset(0.62, 0.90),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'sea_02',
    name: '牵手踏浪',
    category: CouplePoseCategory.seasideBack,
    tip: '中间牵手留出呼吸空隙，步伐错开更有流动感',
    prop: PosePropKind.horizon,
    propAnchor: Offset(0.5, 0.30),
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.34, 0.41),
        headRadius: 0.046,
        neck: Offset(0.34, 0.47),
        leftShoulder: Offset(0.28, 0.51),
        rightShoulder: Offset(0.41, 0.51),
        waist: Offset(0.35, 0.68),
        leftElbow: Offset(0.24, 0.61),
        leftHand: Offset(0.25, 0.71),
        rightElbow: Offset(0.44, 0.61),
        rightHand: Offset(0.50, 0.68),
        leftHip: Offset(0.31, 0.70),
        rightHip: Offset(0.39, 0.70),
        leftFoot: Offset(0.29, 0.89),
        rightFoot: Offset(0.40, 0.87),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.65, 0.44),
        headRadius: 0.043,
        neck: Offset(0.65, 0.495),
        leftShoulder: Offset(0.59, 0.53),
        rightShoulder: Offset(0.71, 0.53),
        waist: Offset(0.64, 0.69),
        leftElbow: Offset(0.55, 0.62),
        leftHand: Offset(0.50, 0.68),
        rightElbow: Offset(0.75, 0.63),
        rightHand: Offset(0.76, 0.72),
        leftHip: Offset(0.60, 0.71),
        rightHip: Offset(0.68, 0.71),
        leftFoot: Offset(0.59, 0.87),
        rightFoot: Offset(0.70, 0.89),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'sea_03',
    name: '夕阳高举比心',
    category: CouplePoseCategory.seasideBack,
    tip: '逆光拍摄剪影，双臂向上轻合出大心形',
    prop: PosePropKind.heart,
    propAnchor: Offset(0.50, 0.30),
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.39, 0.45),
        headRadius: 0.046,
        neck: Offset(0.39, 0.51),
        leftShoulder: Offset(0.32, 0.55),
        rightShoulder: Offset(0.46, 0.55),
        waist: Offset(0.39, 0.72),
        leftElbow: Offset(0.30, 0.41),
        leftHand: Offset(0.46, 0.31),
        rightElbow: Offset(0.47, 0.66),
        rightHand: Offset(0.46, 0.76),
        leftHip: Offset(0.35, 0.74),
        rightHip: Offset(0.43, 0.74),
        leftFoot: Offset(0.35, 0.91),
        rightFoot: Offset(0.43, 0.91),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.61, 0.47),
        headRadius: 0.043,
        neck: Offset(0.61, 0.525),
        leftShoulder: Offset(0.55, 0.56),
        rightShoulder: Offset(0.67, 0.56),
        waist: Offset(0.61, 0.72),
        leftElbow: Offset(0.53, 0.66),
        leftHand: Offset(0.54, 0.76),
        rightElbow: Offset(0.70, 0.42),
        rightHand: Offset(0.54, 0.31),
        leftHip: Offset(0.57, 0.74),
        rightHip: Offset(0.65, 0.74),
        leftFoot: Offset(0.57, 0.91),
        rightFoot: Offset(0.65, 0.91),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'sea_04',
    name: '靠肩看浪',
    category: CouplePoseCategory.seasideBack,
    tip: '轻靠对方肩头，相机略低仰拍更显温柔松弛',
    prop: PosePropKind.horizon,
    propAnchor: Offset(0.5, 0.36),
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.43, 0.43),
        headRadius: 0.048,
        neck: Offset(0.43, 0.49),
        leftShoulder: Offset(0.35, 0.53),
        rightShoulder: Offset(0.51, 0.53),
        waist: Offset(0.43, 0.72),
        leftElbow: Offset(0.33, 0.65),
        leftHand: Offset(0.35, 0.77),
        rightElbow: Offset(0.56, 0.58),
        rightHand: Offset(0.64, 0.56),
        leftHip: Offset(0.38, 0.74),
        rightHip: Offset(0.48, 0.74),
        leftFoot: Offset(0.38, 0.91),
        rightFoot: Offset(0.47, 0.91),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.54, 0.48),
        headRadius: 0.044,
        neck: Offset(0.56, 0.54),
        leftShoulder: Offset(0.50, 0.56),
        rightShoulder: Offset(0.63, 0.57),
        waist: Offset(0.58, 0.73),
        leftElbow: Offset(0.48, 0.66),
        leftHand: Offset(0.47, 0.75),
        rightElbow: Offset(0.66, 0.67),
        rightHand: Offset(0.65, 0.77),
        leftHip: Offset(0.54, 0.75),
        rightHip: Offset(0.62, 0.75),
        leftFoot: Offset(0.54, 0.91),
        rightFoot: Offset(0.62, 0.91),
      ),
    ],
  ),

  // ==================== 2. 牵手侧影 (4) ====================
  CouplePoseGuide(
    id: 'hand_01',
    name: '回眸牵手',
    category: CouplePoseCategory.handHolding,
    tip: '前方一人半转肩回望，拉近镜头中景构图',
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.33, 0.35),
        headRadius: 0.052,
        neck: Offset(0.34, 0.42),
        leftShoulder: Offset(0.27, 0.47),
        rightShoulder: Offset(0.42, 0.46),
        waist: Offset(0.35, 0.67),
        leftElbow: Offset(0.24, 0.59),
        leftHand: Offset(0.27, 0.71),
        rightElbow: Offset(0.47, 0.57),
        rightHand: Offset(0.54, 0.64),
        leftHip: Offset(0.30, 0.70),
        rightHip: Offset(0.40, 0.70),
        leftFoot: Offset(0.29, 0.90),
        rightFoot: Offset(0.41, 0.90),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.68, 0.39),
        headRadius: 0.048,
        neck: Offset(0.67, 0.45),
        leftShoulder: Offset(0.60, 0.49),
        rightShoulder: Offset(0.74, 0.50),
        waist: Offset(0.67, 0.69),
        leftElbow: Offset(0.58, 0.59),
        leftHand: Offset(0.54, 0.64),
        rightElbow: Offset(0.77, 0.61),
        rightHand: Offset(0.75, 0.73),
        leftHip: Offset(0.62, 0.72),
        rightHip: Offset(0.72, 0.72),
        leftFoot: Offset(0.61, 0.90),
        rightFoot: Offset(0.72, 0.90),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'hand_02',
    name: '奔向远方',
    category: CouplePoseCategory.handHolding,
    tip: '侧向轻跑抓拍，手臂自然拉直呈舒展斜线',
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.32, 0.37),
        headRadius: 0.047,
        neck: Offset(0.31, 0.43),
        leftShoulder: Offset(0.25, 0.47),
        rightShoulder: Offset(0.37, 0.48),
        waist: Offset(0.30, 0.66),
        leftElbow: Offset(0.20, 0.56),
        leftHand: Offset(0.16, 0.64),
        rightElbow: Offset(0.43, 0.55),
        rightHand: Offset(0.51, 0.60),
        leftHip: Offset(0.27, 0.68),
        rightHip: Offset(0.34, 0.68),
        leftFoot: Offset(0.21, 0.87),
        rightFoot: Offset(0.37, 0.89),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.69, 0.40),
        headRadius: 0.044,
        neck: Offset(0.68, 0.46),
        leftShoulder: Offset(0.62, 0.50),
        rightShoulder: Offset(0.74, 0.50),
        waist: Offset(0.66, 0.67),
        leftElbow: Offset(0.57, 0.57),
        leftHand: Offset(0.51, 0.60),
        rightElbow: Offset(0.79, 0.58),
        rightHand: Offset(0.83, 0.66),
        leftHip: Offset(0.62, 0.69),
        rightHip: Offset(0.70, 0.69),
        leftFoot: Offset(0.58, 0.89),
        rightFoot: Offset(0.75, 0.86),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'hand_03',
    name: '面对面双牵',
    category: CouplePoseCategory.handHolding,
    tip: '两人微倾面对面，双手轻搭在画面中轴交汇',
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.36, 0.34),
        headRadius: 0.052,
        neck: Offset(0.36, 0.41),
        leftShoulder: Offset(0.30, 0.46),
        rightShoulder: Offset(0.42, 0.46),
        waist: Offset(0.35, 0.68),
        leftElbow: Offset(0.41, 0.56),
        leftHand: Offset(0.50, 0.61),
        rightElbow: Offset(0.43, 0.59),
        rightHand: Offset(0.50, 0.64),
        leftHip: Offset(0.31, 0.71),
        rightHip: Offset(0.39, 0.71),
        leftFoot: Offset(0.31, 0.90),
        rightFoot: Offset(0.39, 0.90),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.64, 0.37),
        headRadius: 0.049,
        neck: Offset(0.64, 0.44),
        leftShoulder: Offset(0.58, 0.48),
        rightShoulder: Offset(0.70, 0.48),
        waist: Offset(0.65, 0.69),
        leftElbow: Offset(0.57, 0.58),
        leftHand: Offset(0.50, 0.61),
        rightElbow: Offset(0.59, 0.61),
        rightHand: Offset(0.50, 0.64),
        leftHip: Offset(0.61, 0.72),
        rightHip: Offset(0.69, 0.72),
        leftFoot: Offset(0.61, 0.90),
        rightFoot: Offset(0.69, 0.90),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'hand_04',
    name: '轻吻额头',
    category: CouplePoseCategory.handHolding,
    tip: '侧光轮廓最出片，轻闭双眼停顿两秒按下快门',
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.44, 0.34),
        headRadius: 0.056,
        neck: Offset(0.41, 0.42),
        leftShoulder: Offset(0.33, 0.47),
        rightShoulder: Offset(0.48, 0.47),
        waist: Offset(0.40, 0.72),
        leftElbow: Offset(0.34, 0.61),
        leftHand: Offset(0.47, 0.66),
        rightElbow: Offset(0.53, 0.56),
        rightHand: Offset(0.58, 0.46),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.55, 0.40),
        headRadius: 0.052,
        neck: Offset(0.58, 0.47),
        leftShoulder: Offset(0.51, 0.51),
        rightShoulder: Offset(0.65, 0.52),
        waist: Offset(0.58, 0.74),
        leftElbow: Offset(0.49, 0.62),
        leftHand: Offset(0.44, 0.55),
        rightElbow: Offset(0.66, 0.65),
        rightHand: Offset(0.60, 0.73),
      ),
    ],
  ),

  // ==================== 3. 街头回眸 (4) ====================
  CouplePoseGuide(
    id: 'street_01',
    name: '街角回眸',
    category: CouplePoseCategory.streetGlance,
    tip: '利用街道纵深线，两人前后错位半步看向镜头',
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.40, 0.34),
        headRadius: 0.050,
        neck: Offset(0.40, 0.405),
        leftShoulder: Offset(0.33, 0.45),
        rightShoulder: Offset(0.47, 0.45),
        waist: Offset(0.40, 0.65),
        leftElbow: Offset(0.29, 0.56),
        leftHand: Offset(0.31, 0.68),
        rightElbow: Offset(0.50, 0.56),
        rightHand: Offset(0.49, 0.67),
        leftHip: Offset(0.36, 0.67),
        rightHip: Offset(0.44, 0.67),
        leftFoot: Offset(0.35, 0.88),
        rightFoot: Offset(0.45, 0.89),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.60, 0.39),
        headRadius: 0.045,
        neck: Offset(0.60, 0.45),
        leftShoulder: Offset(0.54, 0.49),
        rightShoulder: Offset(0.66, 0.49),
        waist: Offset(0.60, 0.67),
        leftElbow: Offset(0.52, 0.59),
        leftHand: Offset(0.53, 0.69),
        rightElbow: Offset(0.69, 0.59),
        rightHand: Offset(0.67, 0.70),
        leftHip: Offset(0.56, 0.69),
        rightHip: Offset(0.64, 0.69),
        leftFoot: Offset(0.56, 0.87),
        rightFoot: Offset(0.64, 0.88),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'street_02',
    name: '并肩漫步',
    category: CouplePoseCategory.streetGlance,
    tip: '自然迈步聊天，不刻意看镜头更具电影纪实感',
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.38, 0.35),
        headRadius: 0.048,
        neck: Offset(0.38, 0.41),
        leftShoulder: Offset(0.31, 0.45),
        rightShoulder: Offset(0.45, 0.45),
        waist: Offset(0.38, 0.66),
        leftElbow: Offset(0.28, 0.56),
        leftHand: Offset(0.33, 0.65),
        rightElbow: Offset(0.48, 0.56),
        rightHand: Offset(0.47, 0.68),
        leftHip: Offset(0.34, 0.68),
        rightHip: Offset(0.42, 0.68),
        leftFoot: Offset(0.32, 0.89),
        rightFoot: Offset(0.43, 0.87),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.61, 0.38),
        headRadius: 0.046,
        neck: Offset(0.61, 0.44),
        leftShoulder: Offset(0.55, 0.48),
        rightShoulder: Offset(0.67, 0.48),
        waist: Offset(0.61, 0.67),
        leftElbow: Offset(0.52, 0.58),
        leftHand: Offset(0.53, 0.68),
        rightElbow: Offset(0.71, 0.58),
        rightHand: Offset(0.72, 0.69),
        leftHip: Offset(0.57, 0.69),
        rightHip: Offset(0.65, 0.69),
        leftFoot: Offset(0.56, 0.87),
        rightFoot: Offset(0.67, 0.89),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'street_03',
    name: '搭肩酷走',
    category: CouplePoseCategory.streetGlance,
    tip: '手臂轻松搭肩，一人插兜一人比手势更有街头松弛感',
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.42, 0.35),
        headRadius: 0.050,
        neck: Offset(0.42, 0.415),
        leftShoulder: Offset(0.34, 0.46),
        rightShoulder: Offset(0.50, 0.46),
        waist: Offset(0.42, 0.67),
        leftElbow: Offset(0.30, 0.57),
        leftHand: Offset(0.36, 0.67),
        rightElbow: Offset(0.55, 0.49),
        rightHand: Offset(0.65, 0.49),
        leftHip: Offset(0.38, 0.69),
        rightHip: Offset(0.46, 0.69),
        leftFoot: Offset(0.37, 0.90),
        rightFoot: Offset(0.47, 0.90),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.59, 0.39),
        headRadius: 0.046,
        neck: Offset(0.59, 0.45),
        leftShoulder: Offset(0.53, 0.49),
        rightShoulder: Offset(0.65, 0.49),
        waist: Offset(0.59, 0.68),
        leftElbow: Offset(0.50, 0.59),
        leftHand: Offset(0.48, 0.68),
        rightElbow: Offset(0.69, 0.59),
        rightHand: Offset(0.68, 0.70),
        leftHip: Offset(0.55, 0.70),
        rightHip: Offset(0.63, 0.70),
        leftFoot: Offset(0.55, 0.90),
        rightFoot: Offset(0.64, 0.90),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'street_04',
    name: '共撑一伞',
    category: CouplePoseCategory.streetGlance,
    tip: '透明伞或纯色伞轻斜，两人贴近居中更有电影氛围',
    prop: PosePropKind.umbrella,
    propAnchor: Offset(0.50, 0.28),
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.43, 0.42),
        headRadius: 0.046,
        neck: Offset(0.43, 0.48),
        leftShoulder: Offset(0.36, 0.52),
        rightShoulder: Offset(0.50, 0.52),
        waist: Offset(0.43, 0.71),
        leftElbow: Offset(0.33, 0.63),
        leftHand: Offset(0.35, 0.73),
        rightElbow: Offset(0.51, 0.58),
        rightHand: Offset(0.50, 0.49),
        leftHip: Offset(0.39, 0.73),
        rightHip: Offset(0.47, 0.73),
        leftFoot: Offset(0.39, 0.90),
        rightFoot: Offset(0.47, 0.90),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.57, 0.45),
        headRadius: 0.044,
        neck: Offset(0.57, 0.505),
        leftShoulder: Offset(0.51, 0.54),
        rightShoulder: Offset(0.63, 0.54),
        waist: Offset(0.57, 0.71),
        leftElbow: Offset(0.50, 0.62),
        leftHand: Offset(0.48, 0.69),
        rightElbow: Offset(0.66, 0.64),
        rightHand: Offset(0.64, 0.74),
        leftHip: Offset(0.53, 0.73),
        rightHip: Offset(0.61, 0.73),
        leftFoot: Offset(0.53, 0.90),
        rightFoot: Offset(0.61, 0.90),
      ),
    ],
  ),

  // ==================== 4. 靠肩自拍 (4) ====================
  CouplePoseGuide(
    id: 'selfie_01',
    name: '贴脸微笑',
    category: CouplePoseCategory.shoulderSelfie,
    tip: '前摄自拍黄金半身构图，脸颊轻贴向中心微倾',
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.41, 0.43),
        headRadius: 0.088,
        neck: Offset(0.39, 0.54),
        leftShoulder: Offset(0.24, 0.63),
        rightShoulder: Offset(0.51, 0.62),
        waist: Offset(0.37, 0.88),
        leftElbow: Offset(0.20, 0.78),
        leftHand: Offset(0.24, 0.90),
        rightElbow: Offset(0.54, 0.78),
        rightHand: Offset(0.52, 0.90),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.59, 0.46),
        headRadius: 0.082,
        neck: Offset(0.61, 0.56),
        leftShoulder: Offset(0.49, 0.64),
        rightShoulder: Offset(0.75, 0.65),
        waist: Offset(0.62, 0.89),
        leftElbow: Offset(0.47, 0.79),
        leftHand: Offset(0.49, 0.90),
        rightElbow: Offset(0.79, 0.79),
        rightHand: Offset(0.76, 0.90),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'selfie_02',
    name: '靠肩比耶',
    category: CouplePoseCategory.shoulderSelfie,
    tip: '微抬下巴，手掌轻托脸侧更显清爽自然',
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.40, 0.41),
        headRadius: 0.085,
        neck: Offset(0.39, 0.52),
        leftShoulder: Offset(0.25, 0.60),
        rightShoulder: Offset(0.52, 0.60),
        waist: Offset(0.38, 0.88),
        leftElbow: Offset(0.21, 0.74),
        leftHand: Offset(0.26, 0.56),
        rightElbow: Offset(0.55, 0.76),
        rightHand: Offset(0.54, 0.88),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.58, 0.47),
        headRadius: 0.079,
        neck: Offset(0.60, 0.57),
        leftShoulder: Offset(0.49, 0.64),
        rightShoulder: Offset(0.74, 0.65),
        waist: Offset(0.62, 0.89),
        leftElbow: Offset(0.48, 0.78),
        leftHand: Offset(0.49, 0.88),
        rightElbow: Offset(0.78, 0.75),
        rightHand: Offset(0.72, 0.56),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'selfie_03',
    name: '轻托下巴',
    category: CouplePoseCategory.shoulderSelfie,
    tip: '前后小景深构图，前排托腮看镜头、后排歪头微笑',
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.46, 0.49),
        headRadius: 0.086,
        neck: Offset(0.46, 0.60),
        leftShoulder: Offset(0.31, 0.68),
        rightShoulder: Offset(0.61, 0.68),
        waist: Offset(0.46, 0.90),
        leftElbow: Offset(0.30, 0.82),
        leftHand: Offset(0.41, 0.59),
        rightElbow: Offset(0.62, 0.82),
        rightHand: Offset(0.51, 0.59),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.64, 0.36),
        headRadius: 0.072,
        neck: Offset(0.65, 0.45),
        leftShoulder: Offset(0.54, 0.52),
        rightShoulder: Offset(0.77, 0.53),
        waist: Offset(0.66, 0.76),
        leftElbow: Offset(0.52, 0.64),
        leftHand: Offset(0.54, 0.72),
        rightElbow: Offset(0.80, 0.66),
        rightHand: Offset(0.78, 0.78),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'selfie_04',
    name: '背后环抱',
    category: CouplePoseCategory.shoulderSelfie,
    tip: '从身后轻环双肩，头部微错开避免遮挡光线',
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.52, 0.36),
        headRadius: 0.080,
        neck: Offset(0.52, 0.46),
        leftShoulder: Offset(0.36, 0.54),
        rightShoulder: Offset(0.68, 0.54),
        waist: Offset(0.52, 0.82),
        leftElbow: Offset(0.32, 0.68),
        leftHand: Offset(0.48, 0.72),
        rightElbow: Offset(0.72, 0.68),
        rightHand: Offset(0.56, 0.72),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.46, 0.49),
        headRadius: 0.078,
        neck: Offset(0.46, 0.59),
        leftShoulder: Offset(0.34, 0.66),
        rightShoulder: Offset(0.59, 0.66),
        waist: Offset(0.46, 0.90),
        leftElbow: Offset(0.32, 0.79),
        leftHand: Offset(0.42, 0.75),
        rightElbow: Offset(0.61, 0.79),
        rightHand: Offset(0.52, 0.75),
      ),
    ],
  ),

  // ==================== 5. 隔空比心 (4) ====================
  CouplePoseGuide(
    id: 'air_01',
    name: '双手合心',
    category: CouplePoseCategory.airHeart,
    tip: '异地同框首选！每人只比半颗心，合成后严丝合缝',
    prop: PosePropKind.heart,
    propAnchor: Offset(0.50, 0.44),
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.28, 0.39),
        headRadius: 0.068,
        neck: Offset(0.28, 0.48),
        leftShoulder: Offset(0.16, 0.55),
        rightShoulder: Offset(0.39, 0.55),
        waist: Offset(0.28, 0.82),
        leftElbow: Offset(0.14, 0.70),
        leftHand: Offset(0.18, 0.82),
        rightElbow: Offset(0.45, 0.54),
        rightHand: Offset(0.50, 0.45),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.72, 0.41),
        headRadius: 0.064,
        neck: Offset(0.72, 0.49),
        leftShoulder: Offset(0.61, 0.56),
        rightShoulder: Offset(0.84, 0.56),
        waist: Offset(0.72, 0.82),
        leftElbow: Offset(0.55, 0.54),
        leftHand: Offset(0.50, 0.45),
        rightElbow: Offset(0.86, 0.70),
        rightHand: Offset(0.82, 0.82),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'air_02',
    name: '头顶半心',
    category: CouplePoseCategory.airHeart,
    tip: '靠外侧手臂抬过头顶轻弯，轻松拼出对称爱心框',
    prop: PosePropKind.heart,
    propAnchor: Offset(0.50, 0.25),
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.32, 0.43),
        headRadius: 0.064,
        neck: Offset(0.32, 0.51),
        leftShoulder: Offset(0.21, 0.58),
        rightShoulder: Offset(0.43, 0.58),
        waist: Offset(0.32, 0.84),
        leftElbow: Offset(0.18, 0.36),
        leftHand: Offset(0.46, 0.24),
        rightElbow: Offset(0.46, 0.72),
        rightHand: Offset(0.45, 0.84),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.68, 0.44),
        headRadius: 0.062,
        neck: Offset(0.68, 0.52),
        leftShoulder: Offset(0.57, 0.59),
        rightShoulder: Offset(0.79, 0.59),
        waist: Offset(0.68, 0.84),
        leftElbow: Offset(0.54, 0.72),
        leftHand: Offset(0.55, 0.84),
        rightElbow: Offset(0.82, 0.36),
        rightHand: Offset(0.54, 0.24),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'air_03',
    name: '跨屏碰拳',
    category: CouplePoseCategory.airHeart,
    tip: '拳头对准画面正中星标，异地左右双拼一秒对齐',
    prop: PosePropKind.fistSpark,
    propAnchor: Offset(0.50, 0.56),
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.27, 0.40),
        headRadius: 0.066,
        neck: Offset(0.27, 0.49),
        leftShoulder: Offset(0.16, 0.56),
        rightShoulder: Offset(0.38, 0.56),
        waist: Offset(0.27, 0.83),
        leftElbow: Offset(0.14, 0.71),
        leftHand: Offset(0.19, 0.82),
        rightElbow: Offset(0.41, 0.62),
        rightHand: Offset(0.48, 0.56),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.73, 0.42),
        headRadius: 0.063,
        neck: Offset(0.73, 0.50),
        leftShoulder: Offset(0.62, 0.57),
        rightShoulder: Offset(0.84, 0.57),
        waist: Offset(0.73, 0.83),
        leftElbow: Offset(0.59, 0.62),
        leftHand: Offset(0.52, 0.56),
        rightElbow: Offset(0.86, 0.71),
        rightHand: Offset(0.81, 0.82),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'air_04',
    name: '隔空递花',
    category: CouplePoseCategory.airHeart,
    tip: '一人伸手递向中线、一人微倾轻接，浪漫叙事满分',
    prop: PosePropKind.flower,
    propAnchor: Offset(0.50, 0.55),
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.28, 0.41),
        headRadius: 0.065,
        neck: Offset(0.29, 0.49),
        leftShoulder: Offset(0.18, 0.56),
        rightShoulder: Offset(0.39, 0.56),
        waist: Offset(0.29, 0.83),
        leftElbow: Offset(0.16, 0.70),
        leftHand: Offset(0.21, 0.82),
        rightElbow: Offset(0.42, 0.61),
        rightHand: Offset(0.49, 0.56),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.72, 0.43),
        headRadius: 0.062,
        neck: Offset(0.71, 0.51),
        leftShoulder: Offset(0.61, 0.57),
        rightShoulder: Offset(0.82, 0.58),
        waist: Offset(0.71, 0.83),
        leftElbow: Offset(0.58, 0.63),
        leftHand: Offset(0.52, 0.57),
        rightElbow: Offset(0.84, 0.71),
        rightHand: Offset(0.79, 0.82),
      ),
    ],
  ),

  // ==================== 6. 咖啡馆对坐 (4) ====================
  CouplePoseGuide(
    id: 'cafe_01',
    name: '窗边对坐',
    category: CouplePoseCategory.cafeFacing,
    tip: '桌面压在画面下三分之一，自然侧窗光打亮轮廓',
    prop: PosePropKind.cafeTable,
    propAnchor: Offset(0.50, 0.73),
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.29, 0.41),
        headRadius: 0.062,
        neck: Offset(0.29, 0.49),
        leftShoulder: Offset(0.19, 0.55),
        rightShoulder: Offset(0.38, 0.56),
        waist: Offset(0.28, 0.75),
        leftElbow: Offset(0.19, 0.67),
        leftHand: Offset(0.32, 0.72),
        rightElbow: Offset(0.39, 0.67),
        rightHand: Offset(0.44, 0.72),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.71, 0.43),
        headRadius: 0.060,
        neck: Offset(0.71, 0.50),
        leftShoulder: Offset(0.62, 0.56),
        rightShoulder: Offset(0.81, 0.56),
        waist: Offset(0.72, 0.75),
        leftElbow: Offset(0.61, 0.67),
        leftHand: Offset(0.56, 0.72),
        rightElbow: Offset(0.81, 0.67),
        rightHand: Offset(0.69, 0.72),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'cafe_02',
    name: '举杯碰杯',
    category: CouplePoseCategory.cafeFacing,
    tip: '咖啡杯在画面中央交汇，对焦杯沿或眼神都极有故事感',
    prop: PosePropKind.cafeTable,
    propAnchor: Offset(0.50, 0.76),
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.28, 0.40),
        headRadius: 0.062,
        neck: Offset(0.28, 0.48),
        leftShoulder: Offset(0.18, 0.55),
        rightShoulder: Offset(0.38, 0.55),
        waist: Offset(0.28, 0.76),
        leftElbow: Offset(0.18, 0.68),
        leftHand: Offset(0.29, 0.74),
        rightElbow: Offset(0.40, 0.65),
        rightHand: Offset(0.47, 0.57),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.72, 0.42),
        headRadius: 0.060,
        neck: Offset(0.72, 0.50),
        leftShoulder: Offset(0.62, 0.56),
        rightShoulder: Offset(0.82, 0.56),
        waist: Offset(0.72, 0.76),
        leftElbow: Offset(0.60, 0.65),
        leftHand: Offset(0.53, 0.57),
        rightElbow: Offset(0.82, 0.68),
        rightHand: Offset(0.71, 0.74),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'cafe_03',
    name: '托腮凝望',
    category: CouplePoseCategory.cafeFacing,
    tip: '肘部轻撑桌面托腮微笑，另一人轻探身靠近倾听',
    prop: PosePropKind.cafeTable,
    propAnchor: Offset(0.50, 0.74),
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.35, 0.43),
        headRadius: 0.064,
        neck: Offset(0.32, 0.51),
        leftShoulder: Offset(0.22, 0.57),
        rightShoulder: Offset(0.41, 0.58),
        waist: Offset(0.30, 0.75),
        leftElbow: Offset(0.27, 0.73),
        leftHand: Offset(0.35, 0.52),
        rightElbow: Offset(0.42, 0.73),
        rightHand: Offset(0.48, 0.73),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.66, 0.41),
        headRadius: 0.062,
        neck: Offset(0.68, 0.49),
        leftShoulder: Offset(0.58, 0.56),
        rightShoulder: Offset(0.78, 0.56),
        waist: Offset(0.69, 0.75),
        leftElbow: Offset(0.58, 0.72),
        leftHand: Offset(0.64, 0.51),
        rightElbow: Offset(0.77, 0.72),
        rightHand: Offset(0.69, 0.73),
      ),
    ],
  ),
  CouplePoseGuide(
    id: 'cafe_04',
    name: '共读一书',
    category: CouplePoseCategory.cafeFacing,
    tip: '两人肩并肩低头共看一本书或菜单，安静又耐看',
    prop: PosePropKind.book,
    propAnchor: Offset(0.50, 0.69),
    figures: <PoseFigureSpec>[
      PoseFigureSpec(
        headCenter: Offset(0.41, 0.42),
        headRadius: 0.062,
        neck: Offset(0.40, 0.50),
        leftShoulder: Offset(0.29, 0.56),
        rightShoulder: Offset(0.49, 0.56),
        waist: Offset(0.39, 0.78),
        leftElbow: Offset(0.28, 0.69),
        leftHand: Offset(0.42, 0.70),
        rightElbow: Offset(0.50, 0.69),
        rightHand: Offset(0.49, 0.70),
      ),
      PoseFigureSpec(
        headCenter: Offset(0.59, 0.44),
        headRadius: 0.060,
        neck: Offset(0.60, 0.51),
        leftShoulder: Offset(0.51, 0.57),
        rightShoulder: Offset(0.71, 0.57),
        waist: Offset(0.61, 0.78),
        leftElbow: Offset(0.51, 0.69),
        leftHand: Offset(0.51, 0.70),
        rightElbow: Offset(0.72, 0.69),
        rightHand: Offset(0.58, 0.70),
      ),
    ],
  ),
];

/// 按场景筛选姿势列表；传 `null` 返回全部 24 套。
List<CouplePoseGuide> couplePosesForCategory(CouplePoseCategory? category) {
  if (category == null) return kCouplePoseGuides;
  return kCouplePoseGuides
      .where((pose) => pose.category == category)
      .toList(growable: false);
}

/// 极简高审美纯矢量情侣姿势线稿画笔（支持取景器大画布与选择栏缩略卡片复用）。
class CouplePoseGuidePainter extends CustomPainter {
  const CouplePoseGuidePainter({
    required this.pose,
    this.color = const Color(0xD8FFFFFF),
    this.strokeWidth = 1.8,
    this.showGuideGrid = false,
  });

  final CouplePoseGuide pose;
  final Color color;
  final double strokeWidth;
  final bool showGuideGrid;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    final shadowPaint = Paint()
      ..color = const Color(0x44000000)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth + 1.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final linePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final accentPaint = Paint()
      ..color = color.withValues(alpha: (color.a * 0.72).clamp(0.0, 1.0))
      ..style = PaintingStyle.stroke
      ..strokeWidth = (strokeWidth * 0.78).clamp(0.8, 2.0)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    if (showGuideGrid) {
      final gridPaint = Paint()
        ..color = color.withValues(alpha: 0.16)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.6;
      canvas.drawLine(
        Offset(size.width / 3, 0),
        Offset(size.width / 3, size.height),
        gridPaint,
      );
      canvas.drawLine(
        Offset(size.width * 2 / 3, 0),
        Offset(size.width * 2 / 3, size.height),
        gridPaint,
      );
      canvas.drawLine(
        Offset(0, size.height / 3),
        Offset(size.width, size.height / 3),
        gridPaint,
      );
      canvas.drawLine(
        Offset(0, size.height * 2 / 3),
        Offset(size.width, size.height * 2 / 3),
        gridPaint,
      );
    }

    Offset pt(Offset normalized) =>
        Offset(normalized.dx * size.width, normalized.dy * size.height);

    // 1. 绘制道具/环境辅助线
    _paintProp(canvas, size, accentPaint);

    // 2. 绘制人物极简轮廓线稿
    for (final figure in pose.figures) {
      final path = Path();
      final head = pt(figure.headCenter);
      final radius = figure.headRadius * math.min(size.width, size.height);
      path.addOval(Rect.fromCircle(center: head, radius: radius));

      final neck = pt(figure.neck);
      final ls = pt(figure.leftShoulder);
      final rs = pt(figure.rightShoulder);
      final waist = pt(figure.waist);

      // 肩线弧线
      path.moveTo(ls.dx, ls.dy);
      path.quadraticBezierTo(neck.dx, neck.dy + radius * 0.12, rs.dx, rs.dy);

      // 躯干柔美轮廓
      final leftWaist = figure.leftHip != null
          ? pt(figure.leftHip!)
          : Offset(waist.dx - (rs.dx - ls.dx) * 0.34, waist.dy);
      final rightWaist = figure.rightHip != null
          ? pt(figure.rightHip!)
          : Offset(waist.dx + (rs.dx - ls.dx) * 0.34, waist.dy);

      path.moveTo(ls.dx, ls.dy);
      path.quadraticBezierTo(
        (ls.dx + leftWaist.dx) / 2,
        (ls.dy + leftWaist.dy) / 2,
        leftWaist.dx,
        leftWaist.dy,
      );
      path.moveTo(rs.dx, rs.dy);
      path.quadraticBezierTo(
        (rs.dx + rightWaist.dx) / 2,
        (rs.dy + rightWaist.dy) / 2,
        rightWaist.dx,
        rightWaist.dy,
      );

      // 左臂与右臂
      final le = pt(figure.leftElbow);
      final lh = pt(figure.leftHand);
      path.moveTo(ls.dx, ls.dy);
      path.quadraticBezierTo(le.dx, le.dy, lh.dx, lh.dy);

      final re = pt(figure.rightElbow);
      final rh = pt(figure.rightHand);
      path.moveTo(rs.dx, rs.dy);
      path.quadraticBezierTo(re.dx, re.dy, rh.dx, rh.dy);

      // 腿部（全身姿态时绘制）
      if (figure.leftFoot != null && figure.rightFoot != null) {
        final lf = pt(figure.leftFoot!);
        final rf = pt(figure.rightFoot!);
        path.moveTo(leftWaist.dx, leftWaist.dy);
        path.lineTo(lf.dx, lf.dy);
        path.moveTo(rightWaist.dx, rightWaist.dy);
        path.lineTo(rf.dx, rf.dy);
      }

      canvas.drawPath(path, shadowPaint);
      canvas.drawPath(path, linePaint);
    }
  }

  void _paintProp(Canvas canvas, Size size, Paint paint) {
    final anchor = Offset(
      pose.propAnchor.dx * size.width,
      pose.propAnchor.dy * size.height,
    );
    final unit = math.min(size.width, size.height);
    switch (pose.prop) {
      case PosePropKind.none:
        return;
      case PosePropKind.horizon:
        canvas.drawLine(
          Offset(size.width * 0.08, anchor.dy),
          Offset(size.width * 0.92, anchor.dy),
          paint,
        );
      case PosePropKind.heart:
        final r = unit * 0.075;
        final path = Path()
          ..moveTo(anchor.dx, anchor.dy + r * 0.9)
          ..cubicTo(
            anchor.dx - r * 1.4,
            anchor.dy + r * 0.1,
            anchor.dx - r * 1.2,
            anchor.dy - r * 1.1,
            anchor.dx,
            anchor.dy - r * 0.35,
          )
          ..cubicTo(
            anchor.dx + r * 1.2,
            anchor.dy - r * 1.1,
            anchor.dx + r * 1.4,
            anchor.dy + r * 0.1,
            anchor.dx,
            anchor.dy + r * 0.9,
          );
        canvas.drawPath(path, paint);
      case PosePropKind.umbrella:
        final w = unit * 0.34;
        final h = unit * 0.12;
        final path = Path()
          ..moveTo(anchor.dx - w, anchor.dy + h)
          ..quadraticBezierTo(anchor.dx, anchor.dy - h, anchor.dx + w, anchor.dy + h)
          ..moveTo(anchor.dx, anchor.dy)
          ..lineTo(anchor.dx, anchor.dy + unit * 0.24);
        canvas.drawPath(path, paint);
      case PosePropKind.cafeTable:
        canvas.drawLine(
          Offset(size.width * 0.10, anchor.dy),
          Offset(size.width * 0.90, anchor.dy),
          paint,
        );
        final cupW = unit * 0.055;
        final cupH = unit * 0.045;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(anchor.dx - cupW * 1.6, anchor.dy - cupH, cupW, cupH),
            const Radius.circular(3),
          ),
          paint,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(anchor.dx + cupW * 0.6, anchor.dy - cupH, cupW, cupH),
            const Radius.circular(3),
          ),
          paint,
        );
      case PosePropKind.book:
        final w = unit * 0.13;
        final h = unit * 0.06;
        final path = Path()
          ..moveTo(anchor.dx - w, anchor.dy)
          ..quadraticBezierTo(anchor.dx - w * 0.5, anchor.dy - h, anchor.dx, anchor.dy)
          ..quadraticBezierTo(anchor.dx + w * 0.5, anchor.dy - h, anchor.dx + w, anchor.dy);
        canvas.drawPath(path, paint);
      case PosePropKind.flower:
        final r = unit * 0.045;
        canvas.drawCircle(Offset(anchor.dx, anchor.dy - r), r * 0.65, paint);
        canvas.drawLine(
          Offset(anchor.dx, anchor.dy - r * 0.35),
          Offset(anchor.dx, anchor.dy + r * 1.2),
          paint,
        );
      case PosePropKind.fistSpark:
        final r = unit * 0.055;
        for (var i = 0; i < 6; i++) {
          final angle = i * math.pi / 3;
          canvas.drawLine(
            Offset(
              anchor.dx + math.cos(angle) * r * 0.4,
              anchor.dy + math.sin(angle) * r * 0.4,
            ),
            Offset(
              anchor.dx + math.cos(angle) * r,
              anchor.dy + math.sin(angle) * r,
            ),
            paint,
          );
        }
    }
  }

  @override
  bool shouldRepaint(covariant CouplePoseGuidePainter oldDelegate) {
    return oldDelegate.pose != pose ||
        oldDelegate.color != color ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.showGuideGrid != showGuideGrid;
  }
}
