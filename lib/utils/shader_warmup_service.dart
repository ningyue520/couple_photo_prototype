import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

typedef FragmentShaderProgramLoader =
    Future<ui.FragmentProgram> Function(String assetPath);

/// V12.0 M2 (`P-03`) 着色器后台预热缓存服务：
/// - 首帧绘制后静默预热 `silk_aura.frag`、`ink_spread_transition.frag`、`fluted_glass_veil.frag` 3 套着色器，
///   消除用户首次进入看图/墨滴转场/毛玻璃页时的 Impeller 编译首帧卡顿；
/// - 单片元资产全局唯一在途 Future 合并（防重复加载）与失败安全降级。
class ShaderWarmupService {
  ShaderWarmupService._();

  static const List<String> warmupAssetPaths = <String>[
    'shaders/silk_aura.frag',
    'shaders/ink_spread_transition.frag',
    'shaders/fluted_glass_veil.frag',
  ];

  static final Map<String, ui.FragmentProgram> _programs =
      <String, ui.FragmentProgram>{};
  static final Map<String, Future<ui.FragmentProgram?>> _inFlight =
      <String, Future<ui.FragmentProgram?>>{};
  static final Set<String> _failedAssets = <String>{};

  static ui.FragmentProgram? cachedProgram(String assetPath) =>
      _programs[assetPath];

  static bool isWarmedUp(String assetPath) => _programs.containsKey(assetPath);

  static bool hasFailed(String assetPath) => _failedAssets.contains(assetPath);

  /// 加载或命中指定着色器；若失败则返回 `null`（不抛异常，交给调用方降级纯色/渐变绘制）。
  static Future<ui.FragmentProgram?> loadOrGet(
    String assetPath, {
    FragmentShaderProgramLoader? loader,
  }) {
    final existing = _programs[assetPath];
    if (existing != null) {
      return SynchronousFuture<ui.FragmentProgram?>(existing);
    }
    if (_failedAssets.contains(assetPath)) {
      return SynchronousFuture<ui.FragmentProgram?>(null);
    }
    final active = _inFlight[assetPath];
    if (active != null) {
      return active;
    }
    final effectiveLoader = loader ?? ui.FragmentProgram.fromAsset;
    final future = () async {
      try {
        final program = await effectiveLoader(assetPath);
        _programs[assetPath] = program;
        return program;
      } catch (_) {
        _failedAssets.add(assetPath);
        return null;
      } finally {
        _inFlight.remove(assetPath);
      }
    }();
    _inFlight[assetPath] = future;
    return future;
  }

  /// 首帧后预热全部 3 套自定义着色器。
  static Future<int> warmupAll({FragmentShaderProgramLoader? loader}) async {
    final results = await Future.wait<ui.FragmentProgram?>(
      warmupAssetPaths.map((path) => loadOrGet(path, loader: loader)),
    );
    var readyCount = 0;
    for (final p in results) {
      if (p != null) readyCount++;
    }
    return readyCount;
  }

  @visibleForTesting
  static void resetForTesting() {
    _programs.clear();
    _inFlight.clear();
    _failedAssets.clear();
  }
}
