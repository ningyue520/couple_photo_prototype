import 'package:material_ui/material_ui.dart';

/// 《与你同框》V9.0-M2 出版物级 6 级排印标尺：
/// - 严守现代无衬线中文主体气质（绝不改复古花哨字体）；
/// - 仅在数字、日期、刊号、帧号、编号（`NO.001` / `DAY 01`）与 EXIF 铭牌处启用
///   `< 56KB` 子集化精密等宽字体 `WithYouMono`，汉字自动无缝回落系统现代无衬线体。
class ThemeTypography {
  ThemeTypography._();

  /// 子集化开源等宽数字/拉丁/符号展示字族（仅含 ASCII & 出版物符号，零中文覆盖）。
  static const String monoNumeralFamily = 'WithYouMono';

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

  /// 标尺 1 · DisplayNumeral：纪念日大数字、日历大号年份、里程碑醒目数字。
  static TextStyle displayNumeralStyle({
    required Color color,
    double fontSize = 32,
    double letterSpacing = -0.6,
    double height = 1.04,
    FontWeight fontWeight = FontWeight.w600,
  }) {
    return TextStyle(
      fontFamily: monoNumeralFamily,
      fontFamilyFallback: sansBodyFallback,
      fontSize: fontSize,
      fontWeight: fontWeight,
      letterSpacing: letterSpacing,
      height: height,
      color: color,
      fontFeatures: tabularFigures,
    );
  }

  /// 标尺 2 · PageTitle：页面主刊头与相册大标题（保持现代无衬线端正克制气质）。
  static TextStyle titleStyle({
    required Color color,
    double fontSize = 28,
    double letterSpacing = 0.25,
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

  /// 标尺 3 · SectionTitle：区块小标题、卡片主标题、抽屉标题。
  static TextStyle sectionHeadingStyle({
    required Color color,
    double fontSize = 16,
    double letterSpacing = 0.15,
    double height = 1.42,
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

  /// 标尺 4 · Body：正文、悄悄话、胶囊书信、表单输入。
  static TextStyle bodyStyle({
    required Color color,
    double fontSize = 14.5,
    double letterSpacing = 0.0,
    double height = 1.5,
    FontWeight fontWeight = FontWeight.w400,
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

  /// 标尺 5 · EditorialCaption：副标题、时间地点说明、轻量摘要。
  static TextStyle editorialCaptionStyle({
    required Color color,
    double fontSize = 12.2,
    double letterSpacing = 0.2,
    double height = 1.42,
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

  /// 标尺 6 · MonoNumeral：等宽精密数字、日历刊号、帧号、日期与计数。
  static TextStyle numeralStyle({
    required Color color,
    double fontSize = 16,
    double letterSpacing = -0.1,
    double height = 1.12,
    FontWeight fontWeight = FontWeight.w500,
  }) {
    return TextStyle(
      fontFamily: monoNumeralFamily,
      fontFamilyFallback: sansBodyFallback,
      fontSize: fontSize,
      fontWeight: fontWeight,
      letterSpacing: letterSpacing,
      height: height,
      color: color,
      fontFeatures: tabularFigures,
    );
  }

  /// 标尺 6b · MonoMeta：EXIF 拍摄参数、`NO.001` 编号、`DAY 01` 章节标签与极细时间铭牌。
  static TextStyle monoMetaStyle({
    required Color color,
    double fontSize = 11.2,
    double letterSpacing = 0.35,
    double height = 1.25,
    FontWeight fontWeight = FontWeight.w500,
  }) {
    return TextStyle(
      fontFamily: monoNumeralFamily,
      fontFamilyFallback: sansBodyFallback,
      fontSize: fontSize,
      fontWeight: fontWeight,
      letterSpacing: letterSpacing,
      height: height,
      color: color,
      fontFeatures: tabularFigures,
    );
  }

  /// 兼容既有调用方的轻量元信息样式（保持现代无衬线中文 + 等宽数字特性）。
  static TextStyle metaStyle({
    required Color color,
    double fontSize = 12,
    double letterSpacing = 0.22,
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
}
