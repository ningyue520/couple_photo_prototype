import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_window_spec.dart';
import '../../theme/theme_typography.dart';
import '../../widgets/spring_pressable.dart';

/// 看图 / 双人剧场 / 对比页的方向锁状态。
enum ViewerOrientationLockMode {
  unlocked('自动旋转'),
  lockedPortrait('锁定竖屏'),
  lockedLandscape('锁定横屏');

  const ViewerOrientationLockMode(this.label);
  final String label;

  bool get isLocked => this != ViewerOrientationLockMode.unlocked;
}

/// 统一管理看图、双人剧场与双图/时光对比页的 Display P3 / Ultra HDR 色彩窗口
/// 以及重力横屏解锁/方向锁状态（带引用计数，支持页面嵌套互不踩踏，兼容无插件测试环境）。
class ViewerDisplayController {
  ViewerDisplayController._();

  static const MethodChannel _systemUxChannel = MethodChannel(
    'couple_photo_prototype/system_ux',
  );

  static const List<DeviceOrientation> portraitOnly = <DeviceOrientation>[
    DeviceOrientation.portraitUp,
  ];

  static const List<DeviceOrientation> _tabletPortraitLocked =
      <DeviceOrientation>[
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ];

  static const List<DeviceOrientation> allOrientations = <DeviceOrientation>[
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ];

  static const List<DeviceOrientation> _landscapeUnlocked = <DeviceOrientation>[
    DeviceOrientation.portraitUp,
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ];

  static const List<DeviceOrientation> _landscapeLocked = <DeviceOrientation>[
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ];

  static int _hdrRefCount = 0;
  static int _landscapeRefCount = 0;
  static String _currentColorMode = 'default';
  static bool? _confirmedLowPowerAmbientRefresh;
  static bool _requestedLowPowerAmbientRefresh = false;
  static int _refreshModeRequestEpoch = 0;
  static ViewerOrientationLockMode _lockMode =
      ViewerOrientationLockMode.unlocked;
  static final ValueNotifier<ViewerOrientationLockMode>
  orientationLockNotifier = ValueNotifier<ViewerOrientationLockMode>(
    ViewerOrientationLockMode.unlocked,
  );
  static bool _isTabletDevice = false;

  static void _setLockMode(ViewerOrientationLockMode mode) {
    _lockMode = mode;
    if (orientationLockNotifier.value != mode) {
      orientationLockNotifier.value = mode;
    }
  }

  static List<DeviceOrientation> get _portraitLockedForCurrentDevice =>
      isTabletDevice ? _tabletPortraitLocked : portraitOnly;
  static bool? _isTabletDeviceOverride;
  static bool _hasAppliedDefaultOrientations = false;
  static List<DeviceOrientation> _lastAppliedOrientations = portraitOnly;

  /// 当前激活的窗口色彩模式（便于单测与调试断言）。
  static String get currentColorMode => _currentColorMode;

  /// 当前窗口是否处于电子时钟静态低刷省电模式（仅在原生确认成功后反映，便于单测断言）。
  static bool get isLowPowerAmbientRefresh =>
      _confirmedLowPowerAmbientRefresh ?? false;

  /// 当前方向锁状态。
  static ViewerOrientationLockMode get orientationLockMode => _lockMode;

  /// 当前是否按平板设备（`shortestSide >= 600dp`）执行四向自由旋转策略。
  static bool get isTabletDevice => _isTabletDeviceOverride ?? _isTabletDevice;

  /// 最近一次下发给系统窗口的偏好方向列表（便于单测断言）。
  static List<DeviceOrientation> get lastAppliedOrientations =>
      List<DeviceOrientation>.unmodifiable(_lastAppliedOrientations);

  /// 依据设备形态解析应用日常态默认方向：
  /// - 平板（`shortestSide >= 600dp`）：全应用四向自由旋转；
  /// - 手机：日常竖屏锁定（仅看图/剧场/对比页临时解锁横屏）。
  static List<DeviceOrientation> preferredDefaultOrientations({
    required bool isTablet,
  }) {
    return isTablet ? allOrientations : portraitOnly;
  }

  /// 依据逻辑尺寸判定是否平板设备。
  static bool isTabletLogicalSize(Size logicalSize) {
    return AppWindowSpec.isTabletLogicalSize(logicalSize);
  }

  /// 在冷启动或设备形态变化时下发应用日常态方向策略。
  static Future<void> applyAppDefaultOrientations({
    Size? logicalSize,
    bool? isTabletOverride,
  }) async {
    final bool resolvedTablet = isTabletOverride ??
        _isTabletDeviceOverride ??
        (logicalSize != null
            ? AppWindowSpec.isTabletLogicalSize(logicalSize)
            : AppWindowSpec.detectTabletFromDispatcher());
    _isTabletDevice = resolvedTablet;
    _hasAppliedDefaultOrientations = true;
    if (_landscapeRefCount == 0) {
      _setLockMode(ViewerOrientationLockMode.unlocked);
      await _applyOrientations(
        preferredDefaultOrientations(isTablet: isTabletDevice),
      );
    } else if (_lockMode == ViewerOrientationLockMode.unlocked) {
      await _applyOrientations(_unlockedViewerOrientations);
    }
  }

  /// 响应窗口/折叠屏形态变化（如折叠屏外屏 <-> 内屏展开），仅在设备分级变更或首次未同步时更新方向。
  static Future<void> syncDeviceLogicalSize(Size logicalSize) async {
    if (logicalSize.width <= 0 || logicalSize.height <= 0) return;
    final bool nextTablet = AppWindowSpec.isTabletLogicalSize(logicalSize);
    final bool changed =
        !_hasAppliedDefaultOrientations || (_isTabletDevice != nextTablet);
    _isTabletDevice = nextTablet;
    _hasAppliedDefaultOrientations = true;
    if (!changed) return;
    if (_landscapeRefCount == 0) {
      _setLockMode(ViewerOrientationLockMode.unlocked);
      await _applyOrientations(
        preferredDefaultOrientations(isTablet: isTabletDevice),
      );
    } else if (_lockMode == ViewerOrientationLockMode.unlocked) {
      await _applyOrientations(_unlockedViewerOrientations);
    } else if (_lockMode == ViewerOrientationLockMode.lockedPortrait) {
      await _applyOrientations(_portraitLockedForCurrentDevice);
    }
  }

  /// 测试环境显式注入设备形态（`true` 平板 / `false` 手机 / `null` 自动探测）。
  static void setTabletDeviceOverrideForTesting(bool? isTablet) {
    _isTabletDeviceOverride = isTablet;
    if (isTablet != null) {
      _isTabletDevice = isTablet;
    }
  }

  /// 进入全屏摄影/剧场页面时请求启用广色域 / HDR 窗口模式。
  static Future<void> acquireHdrColorMode({String mode = 'hdr'}) async {
    _hdrRefCount += 1;
    final normalized = (mode == 'wide' || mode == 'hdr') ? mode : 'hdr';
    if (_currentColorMode == normalized) return;
    _currentColorMode = normalized;
    await _invokeColorMode(normalized);
  }

  /// 离开页面时归还 HDR 引用；仅当最后一个持有者退出时还原 `'default'`。
  static Future<void> releaseHdrColorMode() async {
    if (_hdrRefCount > 0) {
      _hdrRefCount -= 1;
    }
    if (_hdrRefCount == 0 && _currentColorMode != 'default') {
      _currentColorMode = 'default';
      await _invokeColorMode('default');
    }
  }

  static List<DeviceOrientation> get _unlockedViewerOrientations =>
      isTabletDevice ? allOrientations : _landscapeUnlocked;

  /// 进入看图/剧场/对比页时解锁重力横屏（平板维持四向旋转，手机解锁 portraitUp + 左右横屏）。
  static Future<void> acquireLandscapeSupport() async {
    _landscapeRefCount += 1;
    if (_landscapeRefCount == 1) {
      _setLockMode(ViewerOrientationLockMode.unlocked);
      await _applyOrientations(_unlockedViewerOrientations);
    }
  }

  /// 离开看图/剧场/对比页时归还横屏引用：
  /// - 平板设备（`shortestSide >= 600dp`）：保持四向自由旋转，绝不强掰回竖屏；
  /// - 手机设备：恢复竖屏锁定。
  static Future<void> releaseLandscapeSupport() async {
    if (_landscapeRefCount > 0) {
      _landscapeRefCount -= 1;
    }
    if (_landscapeRefCount == 0) {
      _setLockMode(ViewerOrientationLockMode.unlocked);
      await _applyOrientations(
        preferredDefaultOrientations(isTablet: isTabletDevice),
      );
    }
  }

  /// 切换当前方向锁：
  /// - 若当前未锁定：锁定到当前的竖屏或横屏方向；
  /// - 若当前已锁定：解除锁定恢复重力自动旋转。
  static Future<ViewerOrientationLockMode> toggleOrientationLock({
    required Orientation currentOrientation,
  }) async {
    if (_lockMode.isLocked) {
      _setLockMode(ViewerOrientationLockMode.unlocked);
      await _applyOrientations(_unlockedViewerOrientations);
      return _lockMode;
    }
    if (currentOrientation == Orientation.landscape) {
      _setLockMode(ViewerOrientationLockMode.lockedLandscape);
      await _applyOrientations(_landscapeLocked);
    } else {
      _setLockMode(ViewerOrientationLockMode.lockedPortrait);
      await _applyOrientations(_portraitLockedForCurrentDevice);
    }
    return _lockMode;
  }

  /// 显式设置方向锁模式。
  static Future<void> setOrientationLockMode(
    ViewerOrientationLockMode mode,
  ) async {
    _setLockMode(mode);
    switch (mode) {
      case ViewerOrientationLockMode.unlocked:
        await _applyOrientations(_unlockedViewerOrientations);
      case ViewerOrientationLockMode.lockedPortrait:
        await _applyOrientations(_portraitLockedForCurrentDevice);
      case ViewerOrientationLockMode.lockedLandscape:
        await _applyOrientations(_landscapeLocked);
    }
  }

  /// V12.0 M2 (`P-08`) 动态协商窗口显示刷新率：
  /// `lowPowerAmbient = true` 时切换至 30/60Hz 省电态；交互或退出时瞬切回最高 120Hz+。
  /// 严格区分已获原生确认的状态与最新请求意图，失败绝不误缓存，同值重试必调原生通道。
  static Future<bool> setDisplayRefreshMode({
    required bool lowPowerAmbient,
  }) async {
    if (_confirmedLowPowerAmbientRefresh == lowPowerAmbient &&
        _requestedLowPowerAmbientRefresh == lowPowerAmbient) {
      return true;
    }
    _requestedLowPowerAmbientRefresh = lowPowerAmbient;
    final int epoch = ++_refreshModeRequestEpoch;
    try {
      final raw = await _systemUxChannel.invokeMapMethod<Object?, Object?>(
        'setDisplayRefreshMode',
        <String, Object>{
          'mode': lowPowerAmbient ? 'ambient_low_power' : 'high',
        },
      );
      final bool applied = raw?['ok'] == true;
      if (epoch != _refreshModeRequestEpoch) {
        return false;
      }
      if (applied) {
        _confirmedLowPowerAmbientRefresh = lowPowerAmbient;
      } else if (_confirmedLowPowerAmbientRefresh == lowPowerAmbient) {
        _confirmedLowPowerAmbientRefresh = null;
      }
      return applied;
    } on MissingPluginException {
      if (epoch == _refreshModeRequestEpoch &&
          _confirmedLowPowerAmbientRefresh == lowPowerAmbient) {
        _confirmedLowPowerAmbientRefresh = null;
      }
      return false;
    } on PlatformException {
      if (epoch == _refreshModeRequestEpoch &&
          _confirmedLowPowerAmbientRefresh == lowPowerAmbient) {
        _confirmedLowPowerAmbientRefresh = null;
      }
      return false;
    } catch (_) {
      if (epoch == _refreshModeRequestEpoch &&
          _confirmedLowPowerAmbientRefresh == lowPowerAmbient) {
        _confirmedLowPowerAmbientRefresh = null;
      }
      return false;
    }
  }

  /// 测试环境重置引用计数与方向状态。
  static void resetForTesting() {
    _hdrRefCount = 0;
    _landscapeRefCount = 0;
    _currentColorMode = 'default';
    _confirmedLowPowerAmbientRefresh = null;
    _requestedLowPowerAmbientRefresh = false;
    _refreshModeRequestEpoch = 0;
    _setLockMode(ViewerOrientationLockMode.unlocked);
    _isTabletDevice = false;
    _isTabletDeviceOverride = null;
    _hasAppliedDefaultOrientations = false;
    _lastAppliedOrientations = portraitOnly;
  }

  static Future<void> _invokeColorMode(String mode) async {
    try {
      await _systemUxChannel.invokeMethod<Object?>(
        'setPreferredColorMode',
        <String, Object>{'mode': mode},
      );
    } on MissingPluginException {
      // 测试或旧版宿主无插件时安全忽略
    } on PlatformException {
      // 不影响正常看图与剧场播放
    } catch (_) {}
  }

  static Future<void> _applyOrientations(
    List<DeviceOrientation> orientations,
  ) async {
    _lastAppliedOrientations = List<DeviceOrientation>.unmodifiable(
      orientations,
    );
    try {
      await SystemChrome.setPreferredOrientations(orientations);
    } catch (_) {
      // 测试环境安全忽略
    }
  }
}

/// 纯净态 / 影院态极克制的悬浮「方向锁」小胶囊（支持顶栏单行 36×36 轻图标圆钮与独立 48dp 热区胶囊）。
class ViewerOrientationLockPill extends StatelessWidget {
  const ViewerOrientationLockPill({
    super.key,
    required this.lockMode,
    required this.theme,
    required this.onTap,
    this.darkBackdrop = false,
    this.buttonKey,
    this.compactIconOnly = false,
    this.embeddedInTopBar = false,
  });

  final ViewerOrientationLockMode lockMode;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;
  final bool darkBackdrop;
  final Key? buttonKey;

  /// 仅显示 36×36 圆形图标按钮（供手机看图顶栏单行收纳，彻底消除与同屏条撞车）。
  final bool compactIconOnly;

  /// 嵌入 36dp 高顶栏单行时取消外层 48dp 撑高，与顶栏其他按钮中心齐平。
  final bool embeddedInTopBar;

  @override
  Widget build(BuildContext context) {
    final bool locked = lockMode.isLocked;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Color bg = darkBackdrop
        ? (locked
              ? theme.accent.withValues(alpha: 0.88)
              : const Color(0xB8181614))
        : (locked ? theme.controlActiveBg : theme.glassFillElevated);
    final Color fg = darkBackdrop
        ? (locked ? theme.onAccent : const Color(0xFFFAF8F5))
        : (locked ? theme.controlActiveFg : theme.textPrimary);
    final Color borderColor = darkBackdrop
        ? (locked
              ? theme.accent
              : Colors.white.withValues(alpha: 0.18))
        : (locked ? theme.controlActiveBg : theme.cardBorderColor);

    final IconData icon = switch (lockMode) {
      ViewerOrientationLockMode.unlocked => Icons.screen_rotation_rounded,
      ViewerOrientationLockMode.lockedPortrait =>
        Icons.screen_lock_portrait_rounded,
      ViewerOrientationLockMode.lockedLandscape =>
        Icons.screen_lock_landscape_rounded,
    };

    final String semanticLabel =
        locked ? '${lockMode.label}，点按解除方向锁' : '自动旋转，点按锁定当前方向';

    if (compactIconOnly) {
      return Semantics(
        button: true,
        toggled: locked,
        excludeSemantics: true,
        label: semanticLabel,
        child: Tooltip(
          message: lockMode.label,
          child: SpringPressable(
            key: buttonKey,
            onTap: onTap,
            borderRadius: 999,
            rippleColor: theme.accent,
            hapticCue: 'light_tap',
            child: AnimatedContainer(
              duration: reduceMotion ? Duration.zero : AppMotion.quickSwitch,
              curve: AppMotion.switchCurve,
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: bg,
                border: Border.all(color: borderColor, width: 0.65),
              ),
              child: Icon(icon, size: 17, color: fg),
            ),
          ),
        ),
      );
    }

    final Widget pillCore = SpringPressable(
      key: buttonKey,
      onTap: onTap,
      borderRadius: 999,
      rippleColor: theme.accent,
      hapticCue: 'light_tap',
      child: AnimatedContainer(
        duration: reduceMotion ? Duration.zero : AppMotion.quickSwitch,
        curve: AppMotion.switchCurve,
        height: embeddedInTopBar ? 36 : null,
        padding: EdgeInsets.symmetric(
          horizontal: 10,
          vertical: embeddedInTopBar ? 0 : 6,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: bg,
          border: Border.all(color: borderColor, width: 0.65),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Icon(icon, size: 14, color: fg),
            const SizedBox(width: 5),
            Text(
              lockMode.label,
              maxLines: 1,
              softWrap: false,
              textScaler: MediaQuery.textScalerOf(
                context,
              ).clamp(maxScaleFactor: 1.15),
              style: ThemeTypography.metaStyle(
                color: fg,
                fontSize: 11,
                fontWeight: locked ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );

    return Semantics(
      button: true,
      toggled: locked,
      excludeSemantics: true,
      label: semanticLabel,
      child: embeddedInTopBar
          ? pillCore
          : ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              child: Center(child: pillCore),
            ),
    );
  }
}
