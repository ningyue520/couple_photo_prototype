import 'package:material_ui/material_ui.dart';

/// 《与你同框》V7.0 端正易读排印体系：
/// 坚持横平竖直、清晰耐看、零花哨原则（严禁连笔手写体或难辨认装饰体），
/// 通过思源宋体标题、现代清晰无衬线正文与等宽数字实现出版物级视觉秩序。
class ThemeTypography {
  ThemeTypography._();

  static const List<String> serifDisplayFallback = <String>[
    'Noto Serif SC',
    'Source Han Serif SC',
    'Songti SC',
    'STSong',
    'SimSun',
    'serif',
  ];

  static const List<String> sansBodyFallback = <String>[
    'PingFang SC',
    'Noto Sans SC',
    'Source Han Sans SC',
    'Microsoft YaHei',
    'sans-serif',
  ];

  static const List<FontFeature> tabularFigures = <FontFeature>[
    FontFeature.tabularFigures(),
  ];

  static TextStyle titleStyle({
    required Color color,
    double fontSize = 28,
    double letterSpacing = 1.4,
    double height = 1.18,
    FontWeight fontWeight = FontWeight.w400,
  }) {
    return TextStyle(
      fontFamily: 'serif',
      fontFamilyFallback: serifDisplayFallback,
      fontSize: fontSize,
      fontWeight: fontWeight,
      letterSpacing: letterSpacing,
      height: height,
      color: color,
      fontFeatures: tabularFigures,
    );
  }

  static TextStyle sectionHeadingStyle({
    required Color color,
    double fontSize = 16,
    double letterSpacing = 0.6,
    double height = 1.45,
    FontWeight fontWeight = FontWeight.w500,
  }) {
    return TextStyle(
      fontFamily: 'serif',
      fontFamilyFallback: serifDisplayFallback,
      fontSize: fontSize,
      fontWeight: fontWeight,
      letterSpacing: letterSpacing,
      height: height,
      color: color,
    );
  }

  static TextStyle numeralStyle({
    required Color color,
    double fontSize = 16,
    double letterSpacing = 1.0,
    double height = 1.1,
    FontWeight fontWeight = FontWeight.w400,
  }) {
    return TextStyle(
      fontFamily: 'serif',
      fontFamilyFallback: serifDisplayFallback,
      fontSize: fontSize,
      fontWeight: fontWeight,
      letterSpacing: letterSpacing,
      height: height,
      color: color,
      fontFeatures: tabularFigures,
    );
  }

  static TextStyle metaStyle({
    required Color color,
    double fontSize = 12,
    double letterSpacing = 0.3,
    double height = 1.35,
    FontWeight fontWeight = FontWeight.w400,
  }) {
    return TextStyle(
      fontFamilyFallback: sansBodyFallback,
      fontSize: fontSize,
      fontWeight: fontWeight,
      letterSpacing: letterSpacing,
      height: height,
      color: color,
      fontFeatures: tabularFigures,
    );
  }

  static TextStyle bodyStyle({
    required Color color,
    double fontSize = 14.5,
    double height = 1.5,
    FontWeight fontWeight = FontWeight.w400,
  }) {
    return TextStyle(
      fontFamilyFallback: sansBodyFallback,
      fontSize: fontSize,
      fontWeight: fontWeight,
      height: height,
      color: color,
    );
  }
}
