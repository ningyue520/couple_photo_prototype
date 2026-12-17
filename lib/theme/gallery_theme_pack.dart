import 'package:material_ui/material_ui.dart';

import 'app_motion.dart';

/// 《与你同框》V9.0 六套极净 Apple/Muji 60-30-10 纯色主题标识：
/// 覆盖晨光奶白、海盐云白、青瓷浅雾、静夜暖炭、月光冷灰、石墨深灰六套低饱和纯色与柔光浮卡体系，
/// 保留原有枚举名与 storageValue 兼容旧版持久化数据。
enum GalleryThemeId {
  warmPaper('warm_paper', '晨光奶白', '暖白纯色 · 柔光浮卡', isDark: false),
  seaSalt('sea_salt', '海盐云白', '冰雾纯色 · 轻盈清透', isDark: false),
  teaHerb('tea_herb', '青瓷浅雾', '浅竹纯色 · 淡雅静气', isDark: false),
  eveningCinema('evening_cinema', '静夜暖炭', '深炭纯色 · 静谧高光', isDark: true),
  porcelain('porcelain', '月光冷灰', '美术馆灰 · 极简秩序', isDark: false),
  graphiteSlate('graphite_slate', '石墨深灰', '中性哑灰 · 暗房秩序', isDark: true);

  const GalleryThemeId(
    this.storageValue,
    this.label,
    this.subtitle, {
    required this.isDark,
  });

  final String storageValue;
  final String label;
  final String subtitle;
  final bool isDark;

  static GalleryThemeId fromStorage(String? raw) {
    for (final value in GalleryThemeId.values) {
      if (value.storageValue == raw) return value;
    }
    return GalleryThemeId.warmPaper;
  }
}

/// 维度一：背景表面材质纹理类型。
enum GallerySurfaceTexture {
  cottonPaper,
  seaMistLinen,
  handmadeFiber,
  filmGrainDark,
  porcelainMatte,
  graphiteMatte,
}

/// 维度二：照片装裱相框结构风格。
enum GalleryFrameStyle {
  classicPaperBorder,
  postcardTape,
  specimenDoubleLine,
  cinema35mm,
  galleryRecessedMat,
}

/// 维度三：轻卡片与书签形态风格。
enum GalleryTagStyle {
  foldedLetter,
  seaPostmark,
  herbBookmark,
  cinemaTicket,
  exhibitionTag,
}

/// 维度四：分类栏选中态装帧指示样式。
enum GalleryCategoryIndicatorStyle {
  terracottaUnderline,
  seaPostcardCapsule,
  herbBracketLabel,
  cinemaGoldLine,
  porcelainSolidBox,
}

/// 维度四 & 五：单套深度主题的完整五维实质差异配置包。
class GalleryThemePack {
  const GalleryThemePack({
    required this.id,
    required this.isDark,
    required this.canvasBase,
    required this.paperSurface,
    required this.cardSurface,
    required this.surfaceSecondary,
    required this.textPrimary,
    required Color textSecondary,
    required this.accent,
    required this.onAccent,
    required this.secondaryAccent,
    required this.dangerColor,
    this.onDanger = const Color(0xFFFFFFFF),
    this.successColor = const Color(0xFF2B6241),
    this.onSuccess = const Color(0xFFFFFFFF),
    this.warmGoldInk = const Color(0xFF7D5925),
    this.onWarmGold = const Color(0xFFFFFFFF),
    this.roseInk = const Color(0xFF9C4256),
    this.onRose = const Color(0xFFFFFFFF),
    this.amberInk = const Color(0xFF845B1E),
    required this.controlActiveBg,
    required this.controlActiveFg,
    required this.glassFill,
    required this.glassFillElevated,
    required Color cardBorder,
    required this.cardRadius,
    required this.photoRadius,
    required this.dockRadius,
    required this.usesHardEditorialOutline,
    required this.shadowStrength,
    required this.cardBorderWidth,
    required this.showHeaderSeal,
    required this.showHeaderEditorialRule,
    required this.surfaceTexture,
    required this.frameStyle,
    required this.tagStyle,
    required this.categoryIndicatorStyle,
    required this.titleLetterSpacing,
    required this.motionSpring,
    required this.switchDuration,
    required this.switchCurve,
    this._topSpecularOverride,
    this._opticalShadowInkOverride,
    this._darkShadowWeight,
  // Keep the public named arguments compatible with existing const palettes.
  // ignore: prefer_initializing_formals
  }) : _textSecondary = textSecondary, _cardBorder = cardBorder;

  final GalleryThemeId id;
  final bool isDark;
  final Color canvasBase;
  final Color paperSurface;
  final Color cardSurface;
  final Color surfaceSecondary;
  final Color textPrimary;
  final Color _textSecondary;
  static bool highContrastEnabled = false;

  Color get textSecondary => highContrastEnabled
      ? (isDark ? const Color(0xFFF2F2F2) : const Color(0xFF303030))
      : _textSecondary;
  final Color accent;
  final Color onAccent;
  final Color secondaryAccent;
  final Color dangerColor;
  final Color onDanger;
  final Color successColor;
  final Color onSuccess;
  final Color warmGoldInk;
  final Color onWarmGold;
  final Color roseInk;
  final Color onRose;
  final Color amberInk;
  final Color controlActiveBg;
  final Color controlActiveFg;
  final Color glassFill;
  final Color glassFillElevated;
  final Color _cardBorder;
  Color get cardBorder => highContrastEnabled
      ? Color.lerp(_cardBorder, textSecondary, 0.45)!
      : _cardBorder;
  final double cardRadius;
  final double photoRadius;
  final double dockRadius;
  final bool usesHardEditorialOutline;
  final double shadowStrength;
  final double cardBorderWidth;
  final bool showHeaderSeal;
  final bool showHeaderEditorialRule;
  final GallerySurfaceTexture surfaceTexture;
  final GalleryFrameStyle frameStyle;
  final GalleryTagStyle tagStyle;
  final GalleryCategoryIndicatorStyle categoryIndicatorStyle;
  final double titleLetterSpacing;
  final SpringDescription motionSpring;
  final Duration switchDuration;
  final Curve switchCurve;
  final Color? _topSpecularOverride;
  final Color? _opticalShadowInkOverride;
  final double? _darkShadowWeight;

  String get label => id.label;
  String get subtitle => id.subtitle;

  /// 胶囊/按钮辅助圆角：圆润主题保持大圆胶囊，书签/暗房主题呈温润方圆，建筑展墙风呈微直角。
  double get controlPillRadius =>
      dockRadius >= 24.0 ? 999.0 : (dockRadius * 0.75).clamp(3.0, 12.0);

  /// 顶缘受光微距高光色（浅色柔白微光，深色极淡哑银微光；过渡中平滑插值零跳变）。
  Color get topSpecularColor =>
      _topSpecularOverride ??
      (isDark ? const Color(0x1CFFFFFF) : const Color(0xD6FFFFFF));

  /// 随每套主题冷暖基调微调的阴影墨色，杜绝纯黑死阴影（过渡中平滑插值零跳变）。
  Color get opticalShadowInk =>
      _opticalShadowInkOverride ??
      switch (id) {
        GalleryThemeId.warmPaper => const Color(0xFF2F2A26),
        GalleryThemeId.seaSalt => const Color(0xFF1F2B35),
        GalleryThemeId.teaHerb => const Color(0xFF212D24),
        GalleryThemeId.porcelain => const Color(0xFF222328),
        GalleryThemeId.eveningCinema => const Color(0xFF0A0908),
        GalleryThemeId.graphiteSlate => const Color(0xFF060608),
      };

  double get _effectiveDarkWeight =>
      (_darkShadowWeight ?? (isDark ? 1.0 : 0.0)).clamp(0.0, 1.0);

  /// 双层柔光环境影：近距接触影建立实体着陆感，弥散环境影呈现微距浮卡空气感。
  List<BoxShadow> opticalCardShadows({
    bool compact = false,
    double elevation = 1.0,
  }) {
    if (!elevation.isFinite || shadowStrength <= 0.01 || elevation <= 0.0) {
      return const <BoxShadow>[];
    }
    final clampedElevation = elevation.clamp(0.4, 2.0);
    final strengthScale = (shadowStrength * clampedElevation).clamp(0.0, 1.8);
    final ink = opticalShadowInk;
    final darkW = _effectiveDarkWeight;
    final baseContact = 0.055 + (0.24 - 0.055) * darkW;
    final baseAmbient = 0.075 + (0.34 - 0.075) * darkW;
    final contactAlpha = (baseContact * strengthScale).clamp(0.0, 0.52);
    final ambientAlpha = (baseAmbient * strengthScale).clamp(0.0, 0.62);
    final geomScale = elevation.clamp(0.6, 1.6);
    final contactBlur = (compact ? 4.5 : 7.0) * geomScale;
    final contactY = (compact ? 1.5 : 2.5) * geomScale;
    final ambientBlur = (compact ? 14.0 : 22.0) * geomScale;
    final ambientY = (compact ? 6.0 : 10.0) * geomScale;
    return <BoxShadow>[
      BoxShadow(
        color: ink.withValues(alpha: contactAlpha),
        blurRadius: contactBlur,
        spreadRadius: compact ? -0.5 : -1.0,
        offset: Offset(0, contactY),
      ),
      BoxShadow(
        color: ink.withValues(alpha: ambientAlpha),
        blurRadius: ambientBlur,
        spreadRadius: compact ? -2.0 : -4.0,
        offset: Offset(0, ambientY),
      ),
    ];
  }

  /// 尊重系统无障碍「减少动态效果」的主题形变过渡时长。
  Duration effectiveSwitchDuration(BuildContext context) =>
      AppMotion.reduceMotionOf(context) ? Duration.zero : switchDuration;

  /// V9.0-M1 全色板与数值平滑插值（用于手动切主题、昼夜随光切换与跨分类流光过渡，彻底消除 0.5 处的硬跳闪屏）。
  static GalleryThemePack lerp(
    GalleryThemePack a,
    GalleryThemePack b,
    double t,
  ) {
    final v = t.isNaN ? 0.0 : t.clamp(0.0, 1.0);
    if (v <= 0.0005 || identical(a, b)) return a;
    if (v >= 0.9995) return b;
    final pickB = v >= 0.5;
    double lerpNum(double x, double y) => x + (y - x) * v;
    return GalleryThemePack(
      id: pickB ? b.id : a.id,
      isDark: pickB ? b.isDark : a.isDark,
      canvasBase: Color.lerp(a.canvasBase, b.canvasBase, v)!,
      paperSurface: Color.lerp(a.paperSurface, b.paperSurface, v)!,
      cardSurface: Color.lerp(a.cardSurface, b.cardSurface, v)!,
      surfaceSecondary: Color.lerp(a.surfaceSecondary, b.surfaceSecondary, v)!,
      textPrimary: Color.lerp(a.textPrimary, b.textPrimary, v)!,
      textSecondary: Color.lerp(a.textSecondary, b.textSecondary, v)!,
      accent: Color.lerp(a.accent, b.accent, v)!,
      onAccent: Color.lerp(a.onAccent, b.onAccent, v)!,
      secondaryAccent: Color.lerp(a.secondaryAccent, b.secondaryAccent, v)!,
      dangerColor: Color.lerp(a.dangerColor, b.dangerColor, v)!,
      onDanger: Color.lerp(a.onDanger, b.onDanger, v)!,
      successColor: Color.lerp(a.successColor, b.successColor, v)!,
      onSuccess: Color.lerp(a.onSuccess, b.onSuccess, v)!,
      warmGoldInk: Color.lerp(a.warmGoldInk, b.warmGoldInk, v)!,
      onWarmGold: Color.lerp(a.onWarmGold, b.onWarmGold, v)!,
      roseInk: Color.lerp(a.roseInk, b.roseInk, v)!,
      onRose: Color.lerp(a.onRose, b.onRose, v)!,
      amberInk: Color.lerp(a.amberInk, b.amberInk, v)!,
      controlActiveBg: Color.lerp(a.controlActiveBg, b.controlActiveBg, v)!,
      controlActiveFg: Color.lerp(a.controlActiveFg, b.controlActiveFg, v)!,
      glassFill: Color.lerp(a.glassFill, b.glassFill, v)!,
      glassFillElevated:
          Color.lerp(a.glassFillElevated, b.glassFillElevated, v)!,
      cardBorder: Color.lerp(a.cardBorder, b.cardBorder, v)!,
      cardRadius: lerpNum(a.cardRadius, b.cardRadius),
      photoRadius: lerpNum(a.photoRadius, b.photoRadius),
      dockRadius: lerpNum(a.dockRadius, b.dockRadius),
      usesHardEditorialOutline:
          pickB ? b.usesHardEditorialOutline : a.usesHardEditorialOutline,
      shadowStrength: lerpNum(a.shadowStrength, b.shadowStrength),
      cardBorderWidth: lerpNum(a.cardBorderWidth, b.cardBorderWidth),
      showHeaderSeal: pickB ? b.showHeaderSeal : a.showHeaderSeal,
      showHeaderEditorialRule:
          pickB ? b.showHeaderEditorialRule : a.showHeaderEditorialRule,
      surfaceTexture: pickB ? b.surfaceTexture : a.surfaceTexture,
      frameStyle: pickB ? b.frameStyle : a.frameStyle,
      tagStyle: pickB ? b.tagStyle : a.tagStyle,
      categoryIndicatorStyle:
          pickB ? b.categoryIndicatorStyle : a.categoryIndicatorStyle,
      titleLetterSpacing: lerpNum(a.titleLetterSpacing, b.titleLetterSpacing),
      motionSpring: pickB ? b.motionSpring : a.motionSpring,
      switchDuration: pickB ? b.switchDuration : a.switchDuration,
      switchCurve: pickB ? b.switchCurve : a.switchCurve,
      topSpecularOverride:
          Color.lerp(a.topSpecularColor, b.topSpecularColor, v),
      opticalShadowInkOverride:
          Color.lerp(a.opticalShadowInk, b.opticalShadowInk, v),
      darkShadowWeight: lerpNum(a._effectiveDarkWeight, b._effectiveDarkWeight),
    );
  }

  /// 晨光奶白（默认）：极净暖白纯色画布 + 纯白柔光浮卡 + 温润深暖炭控件（全色阶 WCAG AA >= 4.9:1）。
  static const GalleryThemePack warmPaper = GalleryThemePack(
    id: GalleryThemeId.warmPaper,
    isDark: false,
    canvasBase: Color(0xFFF7F5F0),
    paperSurface: Color(0xFFFFFFFF),
    cardSurface: Color(0xFFFFFFFF),
    surfaceSecondary: Color(0xFFEFECE6),
    textPrimary: Color(0xFF2F2A26),
    textSecondary: Color(0xFF6B635D),
    accent: Color(0xFF7B5F4E),
    onAccent: Color(0xFFFFFFFF),
    secondaryAccent: Color(0xFFC8B8A6),
    dangerColor: Color(0xFFB1394B),
    onDanger: Color(0xFFFFFFFF),
    successColor: Color(0xFF2B6241),
    onSuccess: Color(0xFFFFFFFF),
    warmGoldInk: Color(0xFF7D5925),
    onWarmGold: Color(0xFFFFFFFF),
    roseInk: Color(0xFF9C4256),
    onRose: Color(0xFFFFFFFF),
    amberInk: Color(0xFF845B1E),
    controlActiveBg: Color(0xFF332E2A),
    controlActiveFg: Color(0xFFFAF8F5),
    glassFill: Color(0xEBF7F5F0),
    glassFillElevated: Color(0xFCFFFFFF),
    cardBorder: Color(0x102F2A26),
    cardRadius: 22.0,
    photoRadius: 14.0,
    dockRadius: 28.0,
    usesHardEditorialOutline: false,
    shadowStrength: 0.72,
    cardBorderWidth: 0.6,
    showHeaderSeal: false,
    showHeaderEditorialRule: false,
    surfaceTexture: GallerySurfaceTexture.cottonPaper,
    frameStyle: GalleryFrameStyle.classicPaperBorder,
    tagStyle: GalleryTagStyle.foldedLetter,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.terracottaUnderline,
    titleLetterSpacing: 0.4,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 260.0, damping: 24.0),
    switchDuration: Duration(milliseconds: 280),
    switchCurve: Curves.easeOutCubic,
  );

  /// 海盐云白：冰雾纯色画布 + 轻盈清透纯白浮卡（全色阶 WCAG AA >= 4.9:1）。
  static const GalleryThemePack seaSalt = GalleryThemePack(
    id: GalleryThemeId.seaSalt,
    isDark: false,
    canvasBase: Color(0xFFF1F5F8),
    paperSurface: Color(0xFFFFFFFF),
    cardSurface: Color(0xFFFFFFFF),
    surfaceSecondary: Color(0xFFE5EDF2),
    textPrimary: Color(0xFF24313B),
    textSecondary: Color(0xFF586672),
    accent: Color(0xFF4E677A),
    onAccent: Color(0xFFFFFFFF),
    secondaryAccent: Color(0xFFB8C8D4),
    dangerColor: Color(0xFFA64350),
    onDanger: Color(0xFFFFFFFF),
    successColor: Color(0xFF2B6241),
    onSuccess: Color(0xFFFFFFFF),
    warmGoldInk: Color(0xFF7D5925),
    onWarmGold: Color(0xFFFFFFFF),
    roseInk: Color(0xFF9C4256),
    onRose: Color(0xFFFFFFFF),
    amberInk: Color(0xFF845B1E),
    controlActiveBg: Color(0xFF2C3B47),
    controlActiveFg: Color(0xFFF7FAFC),
    glassFill: Color(0xEBF1F5F8),
    glassFillElevated: Color(0xFCFFFFFF),
    cardBorder: Color(0x1224313B),
    cardRadius: 22.0,
    photoRadius: 14.0,
    dockRadius: 28.0,
    usesHardEditorialOutline: false,
    shadowStrength: 0.65,
    cardBorderWidth: 0.6,
    showHeaderSeal: false,
    showHeaderEditorialRule: false,
    surfaceTexture: GallerySurfaceTexture.seaMistLinen,
    frameStyle: GalleryFrameStyle.postcardTape,
    tagStyle: GalleryTagStyle.seaPostmark,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.seaPostcardCapsule,
    titleLetterSpacing: 0.4,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 320.0, damping: 24.0),
    switchDuration: Duration(milliseconds: 240),
    switchCurve: Curves.easeOutCubic,
  );

  /// 青瓷浅雾：浅竹纯色画布 + 淡雅静气纯白浮卡（全色阶 WCAG AA >= 4.9:1）。
  static const GalleryThemePack teaHerb = GalleryThemePack(
    id: GalleryThemeId.teaHerb,
    isDark: false,
    canvasBase: Color(0xFFF2F5F0),
    paperSurface: Color(0xFFFFFFFF),
    cardSurface: Color(0xFFFFFFFF),
    surfaceSecondary: Color(0xFFE6ECE3),
    textPrimary: Color(0xFF27322A),
    textSecondary: Color(0xFF59675D),
    accent: Color(0xFF526958),
    onAccent: Color(0xFFFFFFFF),
    secondaryAccent: Color(0xFFBAC8BC),
    dangerColor: Color(0xFFA2454B),
    onDanger: Color(0xFFFFFFFF),
    successColor: Color(0xFF2B6241),
    onSuccess: Color(0xFFFFFFFF),
    warmGoldInk: Color(0xFF7D5925),
    onWarmGold: Color(0xFFFFFFFF),
    roseInk: Color(0xFF9C4256),
    onRose: Color(0xFFFFFFFF),
    amberInk: Color(0xFF845B1E),
    controlActiveBg: Color(0xFF2E3B32),
    controlActiveFg: Color(0xFFF7FAF7),
    glassFill: Color(0xEBF2F5F0),
    glassFillElevated: Color(0xFCFFFFFF),
    cardBorder: Color(0x1227322A),
    cardRadius: 22.0,
    photoRadius: 14.0,
    dockRadius: 28.0,
    usesHardEditorialOutline: false,
    shadowStrength: 0.65,
    cardBorderWidth: 0.6,
    showHeaderSeal: false,
    showHeaderEditorialRule: false,
    surfaceTexture: GallerySurfaceTexture.handmadeFiber,
    frameStyle: GalleryFrameStyle.specimenDoubleLine,
    tagStyle: GalleryTagStyle.herbBookmark,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.herbBracketLabel,
    titleLetterSpacing: 0.4,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 250.0, damping: 25.0),
    switchDuration: Duration(milliseconds: 280),
    switchCurve: Curves.easeOutCubic,
  );

  /// 静夜暖炭：深炭纯色画布 + 静谧高光暖炭浮卡（深炭 onAccent 对比度 7.98:1，dangerColor 5.43:1）。
  static const GalleryThemePack eveningCinema = GalleryThemePack(
    id: GalleryThemeId.eveningCinema,
    isDark: true,
    canvasBase: Color(0xFF171615),
    paperSurface: Color(0xFF22201E),
    cardSurface: Color(0xFF22201E),
    surfaceSecondary: Color(0xFF2D2A27),
    textPrimary: Color(0xFFF2EEE8),
    textSecondary: Color(0xFFA59E96),
    accent: Color(0xFFC9A97E),
    onAccent: Color(0xFF1A1816),
    secondaryAccent: Color(0xFF7E6E5D),
    dangerColor: Color(0xFFE28590),
    onDanger: Color(0xFF1A1816),
    successColor: Color(0xFF82BA94),
    onSuccess: Color(0xFF151C17),
    warmGoldInk: Color(0xFFD9B684),
    onWarmGold: Color(0xFF1A1612),
    roseInk: Color(0xFFDF92A3),
    onRose: Color(0xFF1C1416),
    amberInk: Color(0xFFE0B879),
    controlActiveBg: Color(0xFFEAE4DC),
    controlActiveFg: Color(0xFF1E1C1A),
    glassFill: Color(0xE022201E),
    glassFillElevated: Color(0xF5292624),
    cardBorder: Color(0x18F2EEE8),
    cardRadius: 22.0,
    photoRadius: 14.0,
    dockRadius: 28.0,
    usesHardEditorialOutline: false,
    shadowStrength: 0.85,
    cardBorderWidth: 0.6,
    showHeaderSeal: false,
    showHeaderEditorialRule: false,
    surfaceTexture: GallerySurfaceTexture.filmGrainDark,
    frameStyle: GalleryFrameStyle.cinema35mm,
    tagStyle: GalleryTagStyle.cinemaTicket,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.cinemaGoldLine,
    titleLetterSpacing: 0.4,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 220.0, damping: 26.0),
    switchDuration: Duration(milliseconds: 280),
    switchCurve: Curves.easeOutCubic,
  );

  /// 月光冷灰：美术馆极净冷灰纯色画布 + 柔光浮卡（全色阶 WCAG AA >= 4.9:1）。
  static const GalleryThemePack porcelain = GalleryThemePack(
    id: GalleryThemeId.porcelain,
    isDark: false,
    canvasBase: Color(0xFFF3F3F5),
    paperSurface: Color(0xFFFFFFFF),
    cardSurface: Color(0xFFFFFFFF),
    surfaceSecondary: Color(0xFFE8E8EC),
    textPrimary: Color(0xFF25262A),
    textSecondary: Color(0xFF61626A),
    accent: Color(0xFF5E626E),
    onAccent: Color(0xFFFFFFFF),
    secondaryAccent: Color(0xFFC2C4CC),
    dangerColor: Color(0xFFA5404B),
    onDanger: Color(0xFFFFFFFF),
    successColor: Color(0xFF2B6241),
    onSuccess: Color(0xFFFFFFFF),
    warmGoldInk: Color(0xFF7D5925),
    onWarmGold: Color(0xFFFFFFFF),
    roseInk: Color(0xFF9C4256),
    onRose: Color(0xFFFFFFFF),
    amberInk: Color(0xFF845B1E),
    controlActiveBg: Color(0xFF2E3036),
    controlActiveFg: Color(0xFFF8F8FA),
    glassFill: Color(0xEBF3F3F5),
    glassFillElevated: Color(0xFCFFFFFF),
    cardBorder: Color(0x1425262A),
    cardRadius: 20.0,
    photoRadius: 12.0,
    dockRadius: 26.0,
    usesHardEditorialOutline: false,
    shadowStrength: 0.58,
    cardBorderWidth: 0.6,
    showHeaderSeal: false,
    showHeaderEditorialRule: false,
    surfaceTexture: GallerySurfaceTexture.porcelainMatte,
    frameStyle: GalleryFrameStyle.galleryRecessedMat,
    tagStyle: GalleryTagStyle.exhibitionTag,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.porcelainSolidBox,
    titleLetterSpacing: 0.4,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 300.0, damping: 28.0),
    switchDuration: Duration(milliseconds: 240),
    switchCurve: Curves.easeOutCubic,
  );

  /// 石墨深灰：纯粹中性暗房哑灰画布 + 柔和深灰浮卡（全色阶 WCAG AA >= 5.1:1）。
  static const GalleryThemePack graphiteSlate = GalleryThemePack(
    id: GalleryThemeId.graphiteSlate,
    isDark: true,
    canvasBase: Color(0xFF151517),
    paperSurface: Color(0xFF1F1F22),
    cardSurface: Color(0xFF1F1F22),
    surfaceSecondary: Color(0xFF2A2A2E),
    textPrimary: Color(0xFFF2F2F4),
    textSecondary: Color(0xFFA6A6AE),
    accent: Color(0xFFC5C6CC),
    onAccent: Color(0xFF18181B),
    secondaryAccent: Color(0xFF74757C),
    dangerColor: Color(0xFFE88D98),
    onDanger: Color(0xFF18181B),
    successColor: Color(0xFF82BA94),
    onSuccess: Color(0xFF151C17),
    warmGoldInk: Color(0xFFD9B684),
    onWarmGold: Color(0xFF1A1612),
    roseInk: Color(0xFFDF92A3),
    onRose: Color(0xFF1C1416),
    amberInk: Color(0xFFE0B879),
    controlActiveBg: Color(0xFFECECEF),
    controlActiveFg: Color(0xFF18181B),
    glassFill: Color(0xE01F1F22),
    glassFillElevated: Color(0xF5242428),
    cardBorder: Color(0x18F2F2F4),
    cardRadius: 22.0,
    photoRadius: 14.0,
    dockRadius: 28.0,
    usesHardEditorialOutline: false,
    shadowStrength: 0.84,
    cardBorderWidth: 0.6,
    showHeaderSeal: false,
    showHeaderEditorialRule: false,
    surfaceTexture: GallerySurfaceTexture.graphiteMatte,
    frameStyle: GalleryFrameStyle.cinema35mm,
    tagStyle: GalleryTagStyle.cinemaTicket,
    categoryIndicatorStyle: GalleryCategoryIndicatorStyle.cinemaGoldLine,
    titleLetterSpacing: 0.4,
    motionSpring: SpringDescription(mass: 1.0, stiffness: 250.0, damping: 26.0),
    switchDuration: Duration(milliseconds: 280),
    switchCurve: Curves.easeOutCubic,
  );

  static const List<GalleryThemePack> all = <GalleryThemePack>[
    warmPaper,
    seaSalt,
    teaHerb,
    eveningCinema,
    porcelain,
    graphiteSlate,
  ];

  static GalleryThemePack of(GalleryThemeId id) => switch (id) {
    GalleryThemeId.warmPaper => warmPaper,
    GalleryThemeId.seaSalt => seaSalt,
    GalleryThemeId.teaHerb => teaHerb,
    GalleryThemeId.eveningCinema => eveningCinema,
    GalleryThemeId.porcelain => porcelain,
    GalleryThemeId.graphiteSlate => graphiteSlate,
  };
}

/// 昼夜随光主题调度模式。
enum ThemeScheduleMode {
  manual('manual', '手动固定', '保持当前所选主题'),
  system('system', '跟随系统', '随系统明暗自动切换'),
  schedule('schedule', '定时昼夜', '按设定时段自动切换');

  const ThemeScheduleMode(this.storageValue, this.label, this.subtitle);

  final String storageValue;
  final String label;
  final String subtitle;

  static ThemeScheduleMode fromStorage(String? raw) {
    final trimmed = raw?.trim();
    for (final value in ThemeScheduleMode.values) {
      if (value.storageValue == trimmed) return value;
    }
    return ThemeScheduleMode.manual;
  }
}

/// 昼夜随光纯函数解析器（零外部状态依赖，支持常规昼夜与跨午夜反转时段）。
class ThemeScheduleResolver {
  const ThemeScheduleResolver._();

  static const int minutesPerDay = 24 * 60;
  static const int defaultDayStartMinutes = 7 * 60;
  static const int defaultNightStartMinutes = 21 * 60;

  static int normalizeMinutesOfDay(int minutes, {required int fallback}) {
    if (minutes >= 0 && minutes < minutesPerDay) {
      return minutes;
    }
    if (fallback >= 0 && fallback < minutesPerDay) {
      return fallback;
    }
    return defaultDayStartMinutes;
  }

  static GalleryThemeId normalizeDayTheme(GalleryThemeId id) =>
      id.isDark ? GalleryThemeId.warmPaper : id;

  static GalleryThemeId normalizeNightTheme(GalleryThemeId id) =>
      id.isDark ? id : GalleryThemeId.eveningCinema;

  static bool isNightAtMinutes({
    required int currentMinutes,
    required int dayStartMinutes,
    required int nightStartMinutes,
  }) {
    final current =
        ((currentMinutes % minutesPerDay) + minutesPerDay) % minutesPerDay;
    final dayStart = normalizeMinutesOfDay(
      dayStartMinutes,
      fallback: defaultDayStartMinutes,
    );
    final nightStart = normalizeMinutesOfDay(
      nightStartMinutes,
      fallback: defaultNightStartMinutes,
    );
    if (dayStart == nightStart) {
      return false;
    }
    if (dayStart < nightStart) {
      return current < dayStart || current >= nightStart;
    }
    return current >= nightStart && current < dayStart;
  }

  static GalleryThemeId resolve({
    required ThemeScheduleMode mode,
    required GalleryThemeId manualThemeId,
    required GalleryThemeId dayThemeId,
    required GalleryThemeId nightThemeId,
    required bool isSystemDark,
    required int currentMinutesOfDay,
    required int dayStartMinutes,
    required int nightStartMinutes,
  }) {
    final safeDay = normalizeDayTheme(dayThemeId);
    final safeNight = normalizeNightTheme(nightThemeId);
    return switch (mode) {
      ThemeScheduleMode.manual => manualThemeId,
      ThemeScheduleMode.system => isSystemDark ? safeNight : safeDay,
      ThemeScheduleMode.schedule =>
        isNightAtMinutes(
              currentMinutes: currentMinutesOfDay,
              dayStartMinutes: dayStartMinutes,
              nightStartMinutes: nightStartMinutes,
            )
            ? safeNight
            : safeDay,
    };
  }

  static String formatMinutes(int minutes) {
    final normalized =
        ((minutes % minutesPerDay) + minutesPerDay) % minutesPerDay;
    final hour = (normalized ~/ 60).toString().padLeft(2, '0');
    final minute = (normalized % 60).toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  static Duration timeUntilNextBoundary({
    required DateTime now,
    required int dayStartMinutes,
    required int nightStartMinutes,
  }) {
    final dayStart = normalizeMinutesOfDay(
      dayStartMinutes,
      fallback: defaultDayStartMinutes,
    );
    final nightStart = normalizeMinutesOfDay(
      nightStartMinutes,
      fallback: defaultNightStartMinutes,
    );
    final candidates = <DateTime>[];
    for (final boundaryMinutes in <int>[dayStart, nightStart]) {
      final h = boundaryMinutes ~/ 60;
      final m = boundaryMinutes % 60;
      var target = DateTime(now.year, now.month, now.day, h, m);
      if (!target.isAfter(now)) {
        target = DateTime(now.year, now.month, now.day + 1, h, m);
      }
      candidates.add(target);
    }
    candidates.sort();
    final diff = candidates.first.difference(now);
    return diff > Duration.zero ? diff : const Duration(seconds: 1);
  }
}
