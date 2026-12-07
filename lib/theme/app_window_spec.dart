import 'dart:math' as math;
import 'dart:ui' show FlutterView, PlatformDispatcher;

import 'package:material_ui/material_ui.dart';

/// V11.2 全尺寸 6 档响应式窗口分级。
enum AppWindowSizeClass {
  /// `< 360dp`：极窄屏手机（如 320×568 / 320×640）。
  compactNarrow,

  /// `360..599dp`（短边 `< 600dp` 非横屏）：标准手机竖屏（100% 守住 V10 既有像素级视觉与排版）。
  compactPhone,

  /// `shortestSide < 600 && width > height && width >= 560`：手机横屏（永不误判为平板）。
  phoneLandscape,

  /// `shortestSide >= 600` 的竖屏 / 方屏折叠屏展开态。
  tabletPortrait,

  /// `shortestSide >= 600 && 840..1199dp && landscape`：平板横屏。
  tabletLandscape,

  /// `shortestSide >= 600 && >= 1200dp`：超宽平板横屏 / 桌面级大屏。
  ultraWide,
}

/// V11.2 全尺寸 6 档响应式布局引擎。
///
/// 基于 `MediaQuery.sizeOf` 或 `LayoutBuilder` 约束实时计算设备类型、导航形态、
/// 版心限宽、水平留白、相册列数与时间线 5 档双指缩放自适应列数。
@immutable
class AppWindowSpec {
  const AppWindowSpec({
    required this.size,
    required this.sizeClass,
  });

  /// 平板设备短边判定阈值（Material / Android 标准 600dp）。
  static const double tabletShortestSideThreshold = 600.0;

  /// 平板横屏左侧悬浮导航轨总槽位宽度。
  static const double leftNavRailSlotWidth = 80.0;

  /// 平板竖屏底部悬浮 Dock 最大居中宽度。
  static const double tabletPortraitDockMaxWidth = 420.0;

  /// 平板竖屏主页桌立主相框居中限宽。
  static const double tabletPortraitMainFrameMaxWidth = 620.0;

  /// 平板竖屏底部弹层居中限宽。
  static const double tabletBottomSheetMaxWidth = 540.0;

  /// 平板横屏居中精装弹窗最大宽度。
  static const double tabletDialogMaxWidth = 560.0;

  /// 平板横屏右侧全高滑入抽屉宽度。
  static const double tabletSideDrawerWidth = 420.0;

  final Size size;
  final AppWindowSizeClass sizeClass;

  /// 基于逻辑窗口尺寸构建 [AppWindowSpec]。
  factory AppWindowSpec.fromSize(Size size) {
    final double width = size.width.isFinite && size.width > 0 ? size.width : 390.0;
    final double height =
        size.height.isFinite && size.height > 0 ? size.height : 844.0;
    final Size safeSize = Size(width, height);
    final bool landscape = width > height;
    final double shortest = math.min(width, height);

    final AppWindowSizeClass sizeClass;
    if (shortest < tabletShortestSideThreshold) {
      if (landscape && width >= 560.0) {
        sizeClass = AppWindowSizeClass.phoneLandscape;
      } else if (width < 360.0) {
        sizeClass = AppWindowSizeClass.compactNarrow;
      } else {
        sizeClass = AppWindowSizeClass.compactPhone;
      }
    } else if (width >= 1200.0) {
      sizeClass = AppWindowSizeClass.ultraWide;
    } else if (width >= 840.0 && landscape) {
      sizeClass = AppWindowSizeClass.tabletLandscape;
    } else {
      sizeClass = AppWindowSizeClass.tabletPortrait;
    }

    return AppWindowSpec(size: safeSize, sizeClass: sizeClass);
  }

  /// 基于 `MediaQuery.sizeOf(context)` 构建 [AppWindowSpec]。
  factory AppWindowSpec.of(BuildContext context) {
    return AppWindowSpec.fromSize(MediaQuery.sizeOf(context));
  }

  /// 基于 `LayoutBuilder` 约束构建 [AppWindowSpec]。
  factory AppWindowSpec.fromConstraints(
    BoxConstraints constraints, {
    Size? fallbackSize,
  }) {
    final double w = constraints.hasBoundedWidth && constraints.maxWidth > 0
        ? constraints.maxWidth
        : (fallbackSize?.width ?? 390.0);
    final double h = constraints.hasBoundedHeight && constraints.maxHeight > 0
        ? constraints.maxHeight
        : (fallbackSize?.height ?? 844.0);
    return AppWindowSpec.fromSize(Size(w, h));
  }

  /// 静态判定指定逻辑尺寸是否属于平板设备（`shortestSide >= 600dp`）。
  static bool isTabletLogicalSize(Size size) {
    if (!size.width.isFinite || !size.height.isFinite) return false;
    if (size.width <= 0 || size.height <= 0) return false;
    return size.shortestSide >= tabletShortestSideThreshold;
  }

  /// 在 `runApp` 前通过 [PlatformDispatcher] 检测当前主视图是否为平板设备。
  static bool detectTabletFromDispatcher([FlutterView? viewOverride]) {
    final FlutterView? view = viewOverride ??
        (PlatformDispatcher.instance.views.isNotEmpty
            ? PlatformDispatcher.instance.views.first
            : null);
    if (view == null) return false;
    final double dpr = view.devicePixelRatio > 0 ? view.devicePixelRatio : 1.0;
    final Size logical = Size(
      view.physicalSize.width / dpr,
      view.physicalSize.height / dpr,
    );
    return isTabletLogicalSize(logical);
  }

  double get width => size.width;
  double get height => size.height;
  double get shortestSide => size.shortestSide;
  bool get isLandscape => size.width > size.height;
  bool get isPortrait => !isLandscape;

  bool get isCompactNarrow => sizeClass == AppWindowSizeClass.compactNarrow;
  bool get isCompactPhone => sizeClass == AppWindowSizeClass.compactPhone;
  bool get isTabletPortrait => sizeClass == AppWindowSizeClass.tabletPortrait;
  bool get isTabletLandscape => sizeClass == AppWindowSizeClass.tabletLandscape;
  bool get isUltraWide => sizeClass == AppWindowSizeClass.ultraWide;

  /// 是否属于平板级设备（`shortestSide >= 600dp`）。
  bool get isTabletDevice => shortestSide >= tabletShortestSideThreshold;

  /// 是否处于无左侧导航轨的类平板竖屏/方屏态（含平板竖屏、`840×840` 方屏及 `800×700` 折叠屏横持）。
  bool get isTabletPortraitLike => isTabletDevice && !useLeftNavRail;

  /// 是否处于手机布局档（严格等价于 `!isTabletDevice`，永不将手机横屏误判为平板）。
  bool get isPhoneLayout => !isTabletDevice;

  /// 是否为标准手机竖屏（`360..599dp` 且竖屏，100% 零改动守卫）。
  bool get isStandardPhonePortrait => isCompactPhone && isPortrait;

  /// 是否为手机横屏（短边 `< 600dp` 且横屏宽 `>= 560dp`）。
  bool get isPhoneLandscape =>
      !isTabletDevice && isLandscape && width >= 560.0;

  /// 是否为矮视口高度（`< 520dp`，命中手机横屏 `844×390` / `915×412` 及矮分屏）。
  bool get isCompactHeight => height < 520.0;

  /// 是否为矮横屏平板（启用左导航轨且高度 `< 680dp`，命中 `1024×600` 等）。
  bool get isShortTabletLandscape => useLeftNavRail && height < 680.0;

  /// 横屏且宽度达到紧凑双栏阈值（`>= 680dp`，允许手机横屏在单舞台功能页走紧凑分屏）。
  bool get useCompactSplit => isLandscape && width >= 680.0;

  /// 平板横屏 / 超宽横屏启用左侧 `80dp` 悬浮导航轨。
  bool get useLeftNavRail => isTabletDevice && isLandscape && size.width >= 840.0;

  /// 平板横屏启用首页左桌台（40%）+ 右相册墙（60%）双栏排布。
  /// 收紧至 `width >= 960 && height >= 560`，避免 `840×840` 等方屏扣左轨后左栏被挤爆。
  bool get useTwoPaneHome =>
      isTabletDevice && width >= 960.0 && height >= 560.0;

  /// 当前生效的左侧导航轨占用宽度（启用时 `80dp`，否则 `0dp`）。
  double get navRailWidth => useLeftNavRail ? leftNavRailSlotWidth : 0.0;

  /// 长列表滚屏预热缓存高度（像素），平板大屏适当扩大提升 120Hz 快滑就绪率。
  double get scrollCacheExtent =>
      useLeftNavRail ? 960.0 : (isTabletDevice ? 800.0 : 480.0);

  /// 对应的 `ScrollCacheExtent` 规格对象（避免使用已弃用的 `cacheExtent` 参数）。
  ScrollCacheExtent get scrollCacheExtentSpec =>
      ScrollCacheExtent.pixels(scrollCacheExtent);

  /// 统一宽度驱动自适应网格列数公式。
  int gridColumnsForWidth(
    double availW, {
    double targetTileWidth = 172.0,
    int minCols = 2,
    int maxCols = 6,
  }) {
    if (!availW.isFinite || availW <= 0 || targetTileWidth <= 0) {
      return minCols;
    }
    return (availW / targetTileWidth).round().clamp(minCols, maxCols);
  }

  /// 主内容区最大可读版心宽度。
  double get contentMaxWidth => switch (sizeClass) {
    AppWindowSizeClass.compactNarrow => double.infinity,
    AppWindowSizeClass.compactPhone => double.infinity,
    AppWindowSizeClass.phoneLandscape => double.infinity,
    AppWindowSizeClass.tabletPortrait => 760.0,
    AppWindowSizeClass.tabletLandscape => 1120.0,
    AppWindowSizeClass.ultraWide => 1360.0,
  };

  /// 页面标准水平留白。
  double get horizontalPadding => switch (sizeClass) {
    AppWindowSizeClass.compactNarrow => width <= 340.0 ? 16.0 : 20.0,
    AppWindowSizeClass.compactPhone => 20.0,
    AppWindowSizeClass.phoneLandscape => 20.0,
    AppWindowSizeClass.tabletPortrait => 24.0,
    AppWindowSizeClass.tabletLandscape => 28.0,
    AppWindowSizeClass.ultraWide => 32.0,
  };

  /// 相册网格推荐列数。
  int get albumGridColumns => switch (sizeClass) {
    AppWindowSizeClass.compactNarrow => 2,
    AppWindowSizeClass.compactPhone => 2,
    AppWindowSizeClass.phoneLandscape => width >= 760.0 ? 3 : 2,
    AppWindowSizeClass.tabletPortrait => width >= 680.0 ? 3 : 2,
    AppWindowSizeClass.tabletLandscape => 3,
    AppWindowSizeClass.ultraWide => 4,
  };

  /// 平板横屏首页右侧相册封面墙（60% 区域）根据实际可用宽度返回 2 或 3 列。
  int deskRightWallColumnsForWidth(double rightPaneWidth) {
    if (rightPaneWidth >= 560.0) return 3;
    return 2;
  }

  /// 时间线双指 5 档缩放（`0..4`: 粗日 / 中日 / 密日 / 月 / 年）对应列数：
  /// - 手机（含手机横屏）：`2 / 3 / 4 / 月1 / 年1`
  /// - 平板竖（含方屏及 `800×700` 折叠屏展开横持）：`3 / 4 / 5 / 月2 / 年2`
  /// - 平板横（含超宽横屏）：`4 / 6 / 8 / 月3 / 年3`
  int timelineColumnsForDetent(int detent) {
    final int safeDetent = detent.clamp(0, 4);
    if (useLeftNavRail) {
      return const <int>[4, 6, 8, 3, 3][safeDetent];
    }
    if (isTabletDevice) {
      return const <int>[3, 4, 5, 2, 2][safeDetent];
    }
    return const <int>[2, 3, 4, 1, 1][safeDetent];
  }

  /// 当前窗口档位下时间线「按日」3 个列数档位（粗 / 中 / 密）。
  List<int> get timelineDayColumnOptions => <int>[
    timelineColumnsForDetent(0),
    timelineColumnsForDetent(1),
    timelineColumnsForDetent(2),
  ];

  /// 限制内容宽度后的有效内容区宽度（扣除左侧轨与左右留白）。
  double effectiveInnerWidth({double? availableWidth}) {
    final double raw = (availableWidth ?? (width - navRailWidth)) -
        horizontalPadding * 2;
    final double bounded = contentMaxWidth.isFinite
        ? math.min(raw, contentMaxWidth - horizontalPadding * 2)
        : raw;
    return math.max(120.0, bounded);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AppWindowSpec &&
        other.size == size &&
        other.sizeClass == sizeClass;
  }

  @override
  int get hashCode => Object.hash(size, sizeClass);

  @override
  String toString() =>
      'AppWindowSpec(size: $size, class: ${sizeClass.name}, '
      'tablet: $isTabletDevice, rail: $useLeftNavRail)';
}
