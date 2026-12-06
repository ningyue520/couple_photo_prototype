import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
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

  static const List<DeviceOrientation> _portraitOnly = <DeviceOrientation>[
    DeviceOrientation.portraitUp,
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
  static ViewerOrientationLockMode _lockMode =
      ViewerOrientationLockMode.unlocked;

  /// 当前激活的窗口色彩模式（便于单测与调试断言）。
  static String get currentColorMode => _currentColorMode;

  /// 当前方向锁状态。
  static ViewerOrientationLockMode get orientationLockMode => _lockMode;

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

  /// 进入看图/剧场/对比页时解锁重力横屏（portraitUp + landscapeLeft + landscapeRight）。
  static Future<void> acquireLandscapeSupport() async {
    _landscapeRefCount += 1;
    if (_landscapeRefCount == 1) {
      _lockMode = ViewerOrientationLockMode.unlocked;
      await _applyOrientations(_landscapeUnlocked);
    }
  }

  /// 离开看图/剧场/对比页时归还横屏引用；仅当最后一个持有者离开时恢复竖屏锁定。
  static Future<void> releaseLandscapeSupport() async {
    if (_landscapeRefCount > 0) {
      _landscapeRefCount -= 1;
    }
    if (_landscapeRefCount == 0) {
      _lockMode = ViewerOrientationLockMode.unlocked;
      await _applyOrientations(_portraitOnly);
    }
  }

  /// 切换当前方向锁：
  /// - 若当前未锁定：锁定到当前的竖屏或横屏方向；
  /// - 若当前已锁定：解除锁定恢复重力自动旋转。
  static Future<ViewerOrientationLockMode> toggleOrientationLock({
    required Orientation currentOrientation,
  }) async {
    if (_lockMode.isLocked) {
      _lockMode = ViewerOrientationLockMode.unlocked;
      await _applyOrientations(_landscapeUnlocked);
      return _lockMode;
    }
    if (currentOrientation == Orientation.landscape) {
      _lockMode = ViewerOrientationLockMode.lockedLandscape;
      await _applyOrientations(_landscapeLocked);
    } else {
      _lockMode = ViewerOrientationLockMode.lockedPortrait;
      await _applyOrientations(_portraitOnly);
    }
    return _lockMode;
  }

  /// 显式设置方向锁模式。
  static Future<void> setOrientationLockMode(
    ViewerOrientationLockMode mode,
  ) async {
    _lockMode = mode;
    switch (mode) {
      case ViewerOrientationLockMode.unlocked:
        await _applyOrientations(_landscapeUnlocked);
      case ViewerOrientationLockMode.lockedPortrait:
        await _applyOrientations(_portraitOnly);
      case ViewerOrientationLockMode.lockedLandscape:
        await _applyOrientations(_landscapeLocked);
    }
  }

  /// 测试环境重置引用计数。
  static void resetForTesting() {
    _hdrRefCount = 0;
    _landscapeRefCount = 0;
    _currentColorMode = 'default';
    _lockMode = ViewerOrientationLockMode.unlocked;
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
    try {
      await SystemChrome.setPreferredOrientations(orientations);
    } catch (_) {
      // 测试环境安全忽略
    }
  }
}

/// 纯净态 / 影院态极克制的悬浮「方向锁」小胶囊（>= 48dp 点击热区 + 完整 Semantics）。
class ViewerOrientationLockPill extends StatelessWidget {
  const ViewerOrientationLockPill({
    super.key,
    required this.lockMode,
    required this.theme,
    required this.onTap,
    this.darkBackdrop = false,
    this.buttonKey,
  });

  final ViewerOrientationLockMode lockMode;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;
  final bool darkBackdrop;
  final Key? buttonKey;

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

    return Semantics(
      button: true,
      toggled: locked,
      excludeSemantics: true,
      label: locked ? '${lockMode.label}，点按解除方向锁' : '自动旋转，点按锁定当前方向',
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        child: Center(
          child: SpringPressable(
            key: buttonKey,
            onTap: onTap,
            borderRadius: 999,
            rippleColor: theme.accent,
            hapticCue: 'light_tap',
            child: AnimatedContainer(
              duration: reduceMotion
                  ? Duration.zero
                  : AppMotion.quickSwitch,
              curve: AppMotion.switchCurve,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: bg,
                border: Border.all(color: borderColor, width: 0.65),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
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
          ),
        ),
      ),
    );
  }
}
