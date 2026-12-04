import 'package:material_ui/material_ui.dart';

/// 《与你同框》V7.2 现代无衬线排印体系：
/// 全站统一端正清晰的现代无衬线字体，通过克制字重与字距拉出清晰层级。
class ThemeTypography {
  ThemeTypography._();

  static const List<String> serifDisplayFallback = sansBodyFallback;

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
    double letterSpacing = 0.4,
    double height = 1.18,
    FontWeight fontWeight = FontWeight.w600,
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

  static TextStyle sectionHeadingStyle({
    required Color color,
    double fontSize = 16,
    double letterSpacing = 0.2,
    double height = 1.45,
    FontWeight fontWeight = FontWeight.w600,
  }) {
    return TextStyle(
      fontFamilyFallback: sansBodyFallback,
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
    double letterSpacing = 0.4,
    double height = 1.1,
    FontWeight fontWeight = FontWeight.w500,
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
