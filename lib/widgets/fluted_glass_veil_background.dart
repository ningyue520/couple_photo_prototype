import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../utils/shader_warmup_service.dart';

/// 长虹毛玻璃竖纹暗室锁幕的实际渲染路径。
enum FlutedGlassVeilRenderMode {
  /// 离线 GLSL 片元着色器（竖向长虹棱柱周期折射 + 极克制缓慢流动低饱和底晕）。
  glslFlutedShader,

  /// 无 Shader / 着色器加载或运行异常 / 测试强制降级时的极净静态渐变 + CustomPainter 竖向长虹棱纹路径。
  staticFlutedFallback,

  /// 开启系统「减少动态效果（reduceMotion）」时的静态无动画长虹棱纹降级路径。
  reducedMotionStatic,
}

/// 可注入的片元着色器加载器（生产默认 `ui.FragmentProgram.fromAsset`，测试可模拟加载失败或异步延迟）。
typedef FlutedGlassProgramLoader =
    Future<ui.FragmentProgram> Function(String assetPath);

/// 长虹毛玻璃竖纹锁幕的 6 套低饱和主题色板（暖琥珀 / 海盐蓝灰 / 深暖炭，绝不使用刺眼亮蓝）。
@immutable
class FlutedGlassVeilPalette {
  const FlutedGlassVeilPalette({
    required this.baseColor,
    required this.amberGlow,
    required this.seaSaltMist,
    required this.grooveInk,
    required this.specularColor,
    required this.lightFactor,
  });

  /// 基底画布色（深暖炭 / 石墨深炭 / 静谧浅雾纸底）。
  final Color baseColor;

  /// 低饱和温润暖琥珀底晕色。
  final Color amberGlow;

  /// 低饱和海盐蓝灰底晕色。
  final Color seaSaltMist;

  /// 长虹棱柱交界凹槽微影色。
  final Color grooveInk;

  /// 长虹棱柱受光面柔亮脊线色。
  final Color specularColor;

  /// 明暗权重：`0.0` 为深色暗房模式，`1.0` 为浅色清透模式（支持连续插值）。
  final double lightFactor;

  bool get isLight => lightFactor >= 0.5;

  /// 从 `GalleryThemePack` 收口色板令牌构建 [FlutedGlassVeilPalette]。
  factory FlutedGlassVeilPalette.fromTokens(GalleryFlutedVeilColors tokens) {
    return FlutedGlassVeilPalette(
      baseColor: tokens.baseColor,
      amberGlow: tokens.amberGlow,
      seaSaltMist: tokens.seaSaltMist,
      grooveInk: tokens.grooveInk,
      specularColor: tokens.specularColor,
      lightFactor: tokens.lightFactor,
    );
  }

  /// 为指定 [GalleryThemeId] 解析精心调校的低饱和长虹锁幕色板（保障前景主次文字 WCAG AA 可读性）。
  factory FlutedGlassVeilPalette.forThemeId(GalleryThemeId id) =>
      FlutedGlassVeilPalette.fromTokens(
        GalleryThemePack.of(id).flutedVeilColors,
      );

  /// 从 [AdaptivePhotoTheme] 解析当前长虹毛玻璃色板，兼容 6 套主题与明暗连续插值中间态。
  factory FlutedGlassVeilPalette.fromTheme(AdaptivePhotoTheme theme) =>
      FlutedGlassVeilPalette.fromTokens(theme.flutedVeilColors);

  static FlutedGlassVeilPalette lerp(
    FlutedGlassVeilPalette a,
    FlutedGlassVeilPalette b,
    double t,
  ) {
    final double v = t.isNaN ? 0.0 : t.clamp(0.0, 1.0);
    if (v <= 0.0005) return a;
    if (v >= 0.9995) return b;
    return FlutedGlassVeilPalette(
      baseColor: Color.lerp(a.baseColor, b.baseColor, v) ?? a.baseColor,
      amberGlow: Color.lerp(a.amberGlow, b.amberGlow, v) ?? a.amberGlow,
      seaSaltMist: Color.lerp(a.seaSaltMist, b.seaSaltMist, v) ?? a.seaSaltMist,
      grooveInk: Color.lerp(a.grooveInk, b.grooveInk, v) ?? a.grooveInk,
      specularColor:
          Color.lerp(a.specularColor, b.specularColor, v) ?? a.specularColor,
      lightFactor: a.lightFactor + (b.lightFactor - a.lightFactor) * v,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is FlutedGlassVeilPalette &&
            other.baseColor == baseColor &&
            other.amberGlow == amberGlow &&
            other.seaSaltMist == seaSaltMist &&
            other.grooveInk == grooveInk &&
            other.specularColor == specularColor &&
            (other.lightFactor - lightFactor).abs() < 0.0005;
  }

  @override
  int get hashCode => Object.hash(
    baseColor,
    amberGlow,
    seaSaltMist,
    grooveInk,
    specularColor,
    (lightFactor * 1000).round(),
  );
}

/// 交接包 B · 模块 2（双端同步）：长虹毛玻璃竖纹暗室锁幕（`blue-fluted-glass`）。
///
/// 核心能力与工程保障：
/// - 离线轻量 GLSL 片元着色器渲染竖向长虹棱纹周期折射与极克制的缓慢流动低饱和底晕
///   （暖琥珀 / 海盐蓝灰 / 深暖炭），完整适配 6 套 [GalleryThemePack] 并守护 WCAG AA 可读性；
/// - [active] 控制缓慢流动底晕是否运行，`false` 时立即停帧零耗电；
/// - [dismissed] 控制解锁成功时的干脆淡散（默认 [defaultFadeOutDuration] = `220ms`，
///   `reduceMotion` 下瞬切），淡散结束后底层幕层零绘制开销，且 [child] 始终保持清晰无遮挡；
/// - 三级优雅降级：`FragmentProgram.fromAsset` 失败、运行时异常、[forceFallbackForTest] 为 `true`
///   或开启 `AppMotion.reduceMotionOf(context)` 时，自动零异常降级为极净静态渐变 + `CustomPainter`
///   精致竖向长虹棱纹背景；
/// - 自动监听 [WidgetsBindingObserver] 应用生命周期与 [TickerMode.of]，页面不可见/离屏/切后台时
///   立即暂停 `AnimationController` 零耗电，并在 `dispose()` 时严格释放全部控制器与 `FragmentShader`。
class FlutedGlassVeilBackground extends StatefulWidget {
  const FlutedGlassVeilBackground({
    super.key,
    required this.theme,
    this.active = true,
    this.dismissed = false,
    this.fadeOutDuration = defaultFadeOutDuration,
    this.forceFallbackForTest,
    this.shaderProgramLoader,
    this.onRenderModeChanged,
    this.onFlowRunningChanged,
    this.child,
  });

  /// 离线 GLSL 片元着色器资产路径。
  static const String shaderAssetPath = 'shaders/fluted_glass_veil.frag';

  /// 解锁成功时锁幕淡散的默认时长（220ms 干脆利落，进入暗室看图 0 遮挡）。
  static const Duration defaultFadeOutDuration = Duration(milliseconds: 220);

  /// 底层低饱和光晕缓慢流动一整周的周期时长（2*PI 无缝循环，克制静谧）。
  static const Duration defaultFlowCycleDuration = Duration(seconds: 18);

  /// 仅供单元测试在用例间重置全局着色器缓存。
  @visibleForTesting
  static void resetShaderCacheForTesting() {
    _FlutedGlassVeilBackgroundState._cachedProgram = null;
    _FlutedGlassVeilBackgroundState._globalLoadFailed = false;
  }

  /// 仅供单元测试查询全局着色器缓存是否标记失败。
  @visibleForTesting
  static bool get isShaderLoadFailedForTesting =>
      _FlutedGlassVeilBackgroundState._globalLoadFailed;

  /// 当前自适应主题（自动解析 6 套 `GalleryThemePack` 专属低饱和锁幕色板）。
  final AdaptivePhotoTheme theme;

  /// 是否保持流动动画激活；为 `false` 时立即暂停底层流动 `AnimationController`（保留静态锁幕、零耗电）。
  final bool active;

  /// 是否已解锁淡散锁幕；切换为 `true` 时立即停帧，并在 [fadeOutDuration]（默认 220ms）内干脆淡散至不可见。
  final bool dismissed;

  /// 解锁淡散（或重新锁护淡入）过渡时长，默认 `220ms`。
  final Duration fadeOutDuration;

  /// 测试钩子：为 `true` 时强制跳过 GLSL Shader，走极净静态 `CustomPainter` 长虹竖纹降级路径。
  final bool? forceFallbackForTest;

  /// 可选着色器加载器（测试可注入模拟加载失败、异常或延迟加载）。
  final FlutedGlassProgramLoader? shaderProgramLoader;

  /// 可选渲染模式变更通知（供单测核验实际运行的降级路径）。
  final ValueChanged<FlutedGlassVeilRenderMode>? onRenderModeChanged;

  /// 可选流动动画运行状态变更通知（供单测核验离屏 / `active: false` / 解锁后真实停帧）。
  final ValueChanged<bool>? onFlowRunningChanged;

  /// 可选前景子树（位于锁幕背景层之上，不受 [dismissed] 淡散影响）。
  final Widget? child;

  @override
  State<FlutedGlassVeilBackground> createState() =>
      _FlutedGlassVeilBackgroundState();
}

class _FlutedGlassVeilBackgroundState extends State<FlutedGlassVeilBackground>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static ui.FragmentProgram? _cachedProgram;
  static bool _globalLoadFailed = false;

  /// 18 秒极慢底晕节流步进（~25fps / 40ms），相比 120Hz 满帧可降 GPU 负载 ~79%，视觉零差异。
  static const int _flowThrottleStepMs = 40;

  /// 缓存测试 Binding 探测结果：Release 模式常量短路为 `false`（100% 免疫 `-Pobfuscate` 且零热路径分配）。
  static final bool _isFlutterTestBinding = kReleaseMode
      ? false
      : WidgetsBinding.instance.runtimeType.toString().contains(
          'TestWidgetsFlutterBinding',
        );

  late final Ticker _flowTicker;
  late final AnimationController _veilOpacityController;
  final ValueNotifier<double> _flowPhaseNotifier = ValueNotifier<double>(0.0);
  final ValueNotifier<int> _paintSyncNotifier = ValueNotifier<int>(0);
  late final Listenable _paintRepaint;
  final Paint _reusablePaint = Paint();

  Duration? _lastTickElapsed;
  double _accumulatedFlowMs = 0.0;
  double _sinceLastRepaintMs = 0.0;

  ui.FragmentShader? _shader;
  bool _shaderFailed = false;
  bool _isAppBackgrounded = false;
  bool _disposed = false;
  bool _didResolveInitialDependencies = false;

  late FlutedGlassVeilPalette _palette;
  FlutedGlassVeilRenderMode? _lastReportedMode;
  bool? _lastReportedFlowRunning;

  /// 是否强制走静态长虹竖纹降级：
  /// - 显式传入 [widget.forceFallbackForTest] 时严格以调用方为准；
  /// - 未显式指定且未注入测试 [widget.shaderProgramLoader] 时，`flutter_test` 渲染器下默认静态降级，
  ///   避免无限流动动画阻塞 `pumpAndSettle()`，真机环境 100% 运行 GLSL 流动锁幕。
  bool get _shouldForceFallback {
    final bool? explicit = widget.forceFallbackForTest;
    if (explicit != null) {
      return explicit;
    }
    if (widget.shaderProgramLoader != null) {
      return false;
    }
    return _isFlutterTestBinding;
  }

  bool get _usesGlobalCache =>
      widget.shaderProgramLoader == null && !_shouldForceFallback;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _palette = FlutedGlassVeilPalette.fromTheme(widget.theme);

    _flowTicker = createTicker(_onFlowTick);
    _veilOpacityController = AnimationController(
      vsync: this,
      duration: widget.fadeOutDuration,
      value: widget.dismissed ? 0.0 : 1.0,
    )..addStatusListener(_onVeilOpacityStatus);

    _paintRepaint = Listenable.merge(<Listenable>[
      _flowPhaseNotifier,
      _veilOpacityController,
      _paintSyncNotifier,
    ]);

    final ui.AppLifecycleState? initialLifecycle =
        WidgetsBinding.instance.lifecycleState;
    _isAppBackgrounded = _isBackgroundState(initialLifecycle);

    if (!_shouldForceFallback) {
      if (_usesGlobalCache && _cachedProgram != null) {
        try {
          _shader = _cachedProgram!.fragmentShader();
          _shaderFailed = false;
        } catch (_) {
          _shaderFailed = true;
          _globalLoadFailed = true;
        }
      } else {
        unawaited(_loadShader());
      }
    }
  }

  void _onFlowTick(Duration elapsed) {
    if (_disposed) {
      return;
    }
    final Duration? prev = _lastTickElapsed;
    _lastTickElapsed = elapsed;
    if (prev == null) {
      return;
    }
    final double deltaMs =
        (elapsed - prev).inMicroseconds / Duration.microsecondsPerMillisecond;
    if (deltaMs <= 0.0 || !deltaMs.isFinite) {
      return;
    }
    final double clampedDeltaMs = deltaMs.clamp(0.0, 250.0);
    final double cycleMs = FlutedGlassVeilBackground
        .defaultFlowCycleDuration
        .inMilliseconds
        .toDouble();
    _accumulatedFlowMs = (_accumulatedFlowMs + clampedDeltaMs) % cycleMs;
    _sinceLastRepaintMs += clampedDeltaMs;
    if (_sinceLastRepaintMs >= _flowThrottleStepMs) {
      _sinceLastRepaintMs = 0.0;
      _flowPhaseNotifier.value = (_accumulatedFlowMs / cycleMs) * math.pi * 2.0;
    }
  }

  bool _isBackgroundState(ui.AppLifecycleState? state) {
    return state == ui.AppLifecycleState.inactive ||
        state == ui.AppLifecycleState.hidden ||
        state == ui.AppLifecycleState.paused ||
        state == ui.AppLifecycleState.detached;
  }

  void _onVeilOpacityStatus(AnimationStatus status) {
    if (_disposed || !mounted) {
      return;
    }
    if (status == AnimationStatus.dismissed ||
        status == AnimationStatus.completed) {
      // 淡散完成后触发一次轻量重建，使完全透明时彻底跳过底层 CustomPaint
      setState(() {});
    }
  }

  Future<void> _loadShader() async {
    if (_disposed || _shouldForceFallback) {
      return;
    }
    if (_usesGlobalCache && _globalLoadFailed) {
      _shaderFailed = true;
      return;
    }

    try {
      final ui.FragmentProgram program;
      if (_usesGlobalCache && _cachedProgram != null) {
        program = _cachedProgram!;
      } else if (_usesGlobalCache) {
        final ui.FragmentProgram? loaded =
            ShaderWarmupService.cachedProgram(
              FlutedGlassVeilBackground.shaderAssetPath,
            ) ??
            await ShaderWarmupService.loadOrGet(
              FlutedGlassVeilBackground.shaderAssetPath,
            );
        if (loaded == null) {
          _globalLoadFailed = true;
          if (!_disposed && mounted) {
            setState(() {
              _shaderFailed = true;
              _disposeShader();
            });
            _syncFlowAnimation();
          }
          return;
        }
        _cachedProgram = loaded;
        program = loaded;
      } else {
        final FlutedGlassProgramLoader loader =
            widget.shaderProgramLoader ?? ui.FragmentProgram.fromAsset;
        program = await loader(FlutedGlassVeilBackground.shaderAssetPath);
      }

      if (_disposed || !mounted || _shouldForceFallback) {
        return;
      }

      final ui.FragmentShader nextShader = program.fragmentShader();
      if (_disposed || !mounted || _shouldForceFallback) {
        nextShader.dispose();
        return;
      }

      _disposeShader();
      setState(() {
        _shader = nextShader;
        _shaderFailed = false;
      });
      _syncFlowAnimation();
    } catch (_) {
      if (_usesGlobalCache) {
        _globalLoadFailed = true;
      }
      if (!_disposed && mounted) {
        setState(() {
          _shaderFailed = true;
          _disposeShader();
        });
        _syncFlowAnimation();
      }
    }
  }

  void _disposeShader() {
    _shader?.dispose();
    _shader = null;
  }

  void _handleShaderRuntimeError() {
    if (_disposed || _shaderFailed) {
      return;
    }
    _shaderFailed = true;
    if (_usesGlobalCache) {
      _globalLoadFailed = true;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || !mounted) {
        return;
      }
      setState(() {
        _disposeShader();
      });
      _syncFlowAnimation();
    });
  }

  @override
  void didChangeAppLifecycleState(ui.AppLifecycleState state) {
    final bool nextBackgrounded = _isBackgroundState(state);
    if (nextBackgrounded == _isAppBackgrounded) {
      return;
    }
    _isAppBackgrounded = nextBackgrounded;
    _syncFlowAnimation();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _didResolveInitialDependencies = true;
    _syncFlowAnimation();
  }

  @override
  void didUpdateWidget(covariant FlutedGlassVeilBackground oldWidget) {
    super.didUpdateWidget(oldWidget);

    final FlutedGlassVeilPalette nextPalette = FlutedGlassVeilPalette.fromTheme(
      widget.theme,
    );
    if (nextPalette != _palette) {
      _palette = nextPalette;
      _paintSyncNotifier.value++;
    }

    if (oldWidget.fadeOutDuration != widget.fadeOutDuration) {
      _veilOpacityController.duration = widget.fadeOutDuration;
    }

    if (oldWidget.dismissed != widget.dismissed) {
      _syncVeilDismissal();
    }

    if (oldWidget.forceFallbackForTest != widget.forceFallbackForTest ||
        oldWidget.shaderProgramLoader != widget.shaderProgramLoader) {
      if (_shouldForceFallback) {
        _disposeShader();
      } else {
        _shaderFailed = false;
        if (_shader == null) {
          unawaited(_loadShader());
        }
      }
    }

    _syncFlowAnimation();
  }

  void _syncVeilDismissal() {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final bool instant =
        reduceMotion || widget.fadeOutDuration <= Duration.zero;
    if (widget.dismissed) {
      if (instant) {
        _veilOpacityController.stop();
        _veilOpacityController.value = 0.0;
        _paintSyncNotifier.value++;
      } else {
        _veilOpacityController.duration = widget.fadeOutDuration;
        unawaited(_veilOpacityController.reverse());
      }
    } else {
      if (instant) {
        _veilOpacityController.stop();
        _veilOpacityController.value = 1.0;
        _paintSyncNotifier.value++;
      } else {
        _veilOpacityController.duration = widget.fadeOutDuration;
        unawaited(_veilOpacityController.forward());
      }
    }
  }

  FlutedGlassVeilRenderMode _resolveRenderMode(bool reduceMotion) {
    if (reduceMotion) {
      return FlutedGlassVeilRenderMode.reducedMotionStatic;
    }
    if (_shouldForceFallback || _shaderFailed || _shader == null) {
      return FlutedGlassVeilRenderMode.staticFlutedFallback;
    }
    return FlutedGlassVeilRenderMode.glslFlutedShader;
  }

  void _syncFlowAnimation() {
    if (_disposed || !mounted || !_didResolveInitialDependencies) {
      return;
    }
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final bool tickerEnabled = TickerMode.valuesOf(context).enabled;
    final FlutedGlassVeilRenderMode mode = _resolveRenderMode(reduceMotion);

    final bool shouldRunFlow =
        widget.active &&
        !widget.dismissed &&
        !_isAppBackgrounded &&
        tickerEnabled &&
        !reduceMotion &&
        mode == FlutedGlassVeilRenderMode.glslFlutedShader;

    if (shouldRunFlow) {
      if (!_flowTicker.isActive) {
        _lastTickElapsed = null;
        _sinceLastRepaintMs = 0.0;
        _flowTicker.start();
      }
    } else {
      if (_flowTicker.isActive) {
        _flowTicker.stop(canceled: false);
      }
      _lastTickElapsed = null;
    }

    _notifyFlowRunningIfNeeded(_flowTicker.isActive);
  }

  void _notifyRenderModeIfNeeded(FlutedGlassVeilRenderMode mode) {
    if (_lastReportedMode == mode) {
      return;
    }
    _lastReportedMode = mode;
    final ValueChanged<FlutedGlassVeilRenderMode>? callback =
        widget.onRenderModeChanged;
    if (callback != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && mounted) {
          callback(mode);
        }
      });
    }
  }

  void _notifyFlowRunningIfNeeded(bool running) {
    if (_lastReportedFlowRunning == running) {
      return;
    }
    _lastReportedFlowRunning = running;
    final ValueChanged<bool>? callback = widget.onFlowRunningChanged;
    if (callback != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && mounted) {
          callback(running);
        }
      });
    }
  }

  double _readVeilOpacity() {
    final double raw = _veilOpacityController.value.clamp(0.0, 1.0);
    if (raw <= 0.001) return 0.0;
    if (raw >= 0.999) return 1.0;
    return Curves.easeOutCubic.transform(raw);
  }

  double _readFlowPhase() => _flowPhaseNotifier.value;

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _veilOpacityController.removeStatusListener(_onVeilOpacityStatus);
    _flowTicker.dispose();
    _veilOpacityController.dispose();
    _flowPhaseNotifier.dispose();
    _paintSyncNotifier.dispose();
    _disposeShader();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final FlutedGlassVeilRenderMode mode = _resolveRenderMode(reduceMotion);
    _notifyRenderModeIfNeeded(mode);

    final bool fullyDismissed =
        widget.dismissed &&
        !_veilOpacityController.isAnimating &&
        _veilOpacityController.value <= 0.001;

    final Widget veilLayer = RepaintBoundary(
      key: const Key('fluted_glass_veil_surface'),
      child: IgnorePointer(
        child: fullyDismissed
            ? const SizedBox.expand()
            : CustomPaint(
                isComplex: true,
                willChange:
                    mode == FlutedGlassVeilRenderMode.glslFlutedShader &&
                    widget.active &&
                    !widget.dismissed &&
                    !_isAppBackgrounded,
                painter: mode == FlutedGlassVeilRenderMode.glslFlutedShader
                    ? _FlutedGlassShaderPainter(
                        repaint: _paintRepaint,
                        shader: _shader!,
                        paintBuffer: _reusablePaint,
                        readPalette: () => _palette,
                        readPhase: _readFlowPhase,
                        readOpacity: _readVeilOpacity,
                        targetPalette: _palette,
                        onRuntimeError: _handleShaderRuntimeError,
                      )
                    : _FlutedGlassFallbackPainter(
                        repaint: _paintRepaint,
                        paintBuffer: _reusablePaint,
                        readPalette: () => _palette,
                        readOpacity: _readVeilOpacity,
                        targetPalette: _palette,
                      ),
                size: Size.infinite,
              ),
      ),
    );

    final Widget? child = widget.child;
    if (child == null) {
      return veilLayer;
    }

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Positioned.fill(child: veilLayer),
        child,
      ],
    );
  }
}

class _FlutedGlassShaderPainter extends CustomPainter {
  _FlutedGlassShaderPainter({
    required Listenable repaint,
    required this.shader,
    required this.paintBuffer,
    required this.readPalette,
    required this.readPhase,
    required this.readOpacity,
    required this.targetPalette,
    required this.onRuntimeError,
  }) : super(repaint: repaint);

  final ui.FragmentShader shader;
  final Paint paintBuffer;
  final FlutedGlassVeilPalette Function() readPalette;
  final double Function() readPhase;
  final double Function() readOpacity;
  final FlutedGlassVeilPalette targetPalette;
  final VoidCallback onRuntimeError;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    final double opacity = readOpacity();
    if (opacity <= 0.001) {
      return;
    }
    final FlutedGlassVeilPalette palette = readPalette();
    final double phase = readPhase();

    try {
      shader
        ..setFloat(0, size.width)
        ..setFloat(1, size.height)
        ..setFloat(2, phase)
        ..setFloat(3, palette.lightFactor)
        ..setFloat(4, opacity)
        ..setFloat(5, palette.baseColor.r)
        ..setFloat(6, palette.baseColor.g)
        ..setFloat(7, palette.baseColor.b)
        ..setFloat(8, palette.amberGlow.r)
        ..setFloat(9, palette.amberGlow.g)
        ..setFloat(10, palette.amberGlow.b)
        ..setFloat(11, palette.seaSaltMist.r)
        ..setFloat(12, palette.seaSaltMist.g)
        ..setFloat(13, palette.seaSaltMist.b)
        ..setFloat(14, palette.specularColor.r)
        ..setFloat(15, palette.specularColor.g)
        ..setFloat(16, palette.specularColor.b);

      paintBuffer
        ..shader = shader
        ..color = Colors.white;
      canvas.drawRect(Offset.zero & size, paintBuffer);
    } catch (_) {
      onRuntimeError();
      _paintStaticFlutedVeil(
        canvas: canvas,
        size: size,
        palette: palette,
        opacity: opacity,
        paintBuffer: paintBuffer,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _FlutedGlassShaderPainter oldDelegate) {
    return oldDelegate.shader != shader ||
        oldDelegate.targetPalette != targetPalette;
  }
}

class _FlutedGlassFallbackPainter extends CustomPainter {
  _FlutedGlassFallbackPainter({
    required Listenable repaint,
    required this.paintBuffer,
    required this.readPalette,
    required this.readOpacity,
    required this.targetPalette,
  }) : super(repaint: repaint);

  final Paint paintBuffer;
  final FlutedGlassVeilPalette Function() readPalette;
  final double Function() readOpacity;
  final FlutedGlassVeilPalette targetPalette;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    final double opacity = readOpacity();
    if (opacity <= 0.001) {
      return;
    }
    _paintStaticFlutedVeil(
      canvas: canvas,
      size: size,
      palette: readPalette(),
      opacity: opacity,
      paintBuffer: paintBuffer,
    );
  }

  @override
  bool shouldRepaint(covariant _FlutedGlassFallbackPainter oldDelegate) {
    return oldDelegate.targetPalette != targetPalette;
  }
}

/// 静态极净降级绘制器（供无 Shader 环境、`reduceMotion` 与着色器运行时兜底共用）：
/// 1) 绘制低饱和基底 + 上部海盐蓝灰与中下偏左暖琥珀柔和底晕；
/// 2) 通过单次 `TileMode.repeated` 光学梯度高效绘出等距竖向长虹压花玻璃棱纹，0 实时模糊、零卡顿。
void _paintStaticFlutedVeil({
  required Canvas canvas,
  required Size size,
  required FlutedGlassVeilPalette palette,
  required double opacity,
  required Paint paintBuffer,
}) {
  final Rect bounds = Offset.zero & size;
  final double alpha = opacity.clamp(0.0, 1.0);
  if (alpha <= 0.001) {
    return;
  }

  final double lf = palette.lightFactor.clamp(0.0, 1.0);

  // 1. 基底画布
  paintBuffer
    ..shader = null
    ..color = palette.baseColor.withValues(alpha: alpha);
  canvas.drawRect(bounds, paintBuffer);

  // 2. 上部海盐蓝灰薄雾底晕
  final Offset seaCenter = Offset(size.width * 0.56, size.height * 0.18);
  final double seaRadius = math.max(size.width, size.height) * 0.84;
  final double seaAlpha = (ui.lerpDouble(0.68, 0.62, lf) ?? 0.65) * alpha;
  paintBuffer
    ..color = Colors.white
    ..shader = RadialGradient(
      center: Alignment(
        (seaCenter.dx / size.width) * 2.0 - 1.0,
        (seaCenter.dy / size.height) * 2.0 - 1.0,
      ),
      radius: seaRadius / math.max(size.shortestSide, 1.0),
      colors: <Color>[
        palette.seaSaltMist.withValues(alpha: seaAlpha),
        palette.seaSaltMist.withValues(alpha: seaAlpha * 0.40),
        palette.seaSaltMist.withValues(alpha: 0.0),
      ],
      stops: const <double>[0.0, 0.50, 1.0],
    ).createShader(bounds);
  canvas.drawRect(bounds, paintBuffer);

  // 2.5 右侧平衡海盐柔雾（兼顾平板横屏键盘底侧通透折射感）
  final Offset sideCenter = Offset(size.width * 0.84, size.height * 0.46);
  final double sideRadius = math.max(size.width, size.height) * 0.68;
  final double sideAlpha = (ui.lerpDouble(0.38, 0.34, lf) ?? 0.36) * alpha;
  paintBuffer.shader = RadialGradient(
    center: Alignment(
      (sideCenter.dx / size.width) * 2.0 - 1.0,
      (sideCenter.dy / size.height) * 2.0 - 1.0,
    ),
    radius: sideRadius / math.max(size.shortestSide, 1.0),
    colors: <Color>[
      palette.seaSaltMist.withValues(alpha: sideAlpha),
      palette.seaSaltMist.withValues(alpha: 0.0),
    ],
    stops: const <double>[0.0, 1.0],
  ).createShader(bounds);
  canvas.drawRect(bounds, paintBuffer);

  // 3. 中下偏左温润暖琥珀底晕
  final Offset amberCenter = Offset(size.width * 0.32, size.height * 0.56);
  final double amberRadius = math.max(size.width, size.height) * 0.78;
  final double amberAlpha = (ui.lerpDouble(0.66, 0.60, lf) ?? 0.63) * alpha;
  paintBuffer.shader = RadialGradient(
    center: Alignment(
      (amberCenter.dx / size.width) * 2.0 - 1.0,
      (amberCenter.dy / size.height) * 2.0 - 1.0,
    ),
    radius: amberRadius / math.max(size.shortestSide, 1.0),
    colors: <Color>[
      palette.amberGlow.withValues(alpha: amberAlpha),
      palette.amberGlow.withValues(alpha: amberAlpha * 0.38),
      palette.amberGlow.withValues(alpha: 0.0),
    ],
    stops: const <double>[0.0, 0.52, 1.0],
  ).createShader(bounds);
  canvas.drawRect(bounds, paintBuffer);

  // 4. 克制底部柔和锚定渐变（保留暖琥珀光晕，绝不压成死黑）
  final double bottomAlpha = (ui.lerpDouble(0.28, 0.18, lf) ?? 0.23) * alpha;
  paintBuffer.shader = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[
      palette.baseColor.withValues(alpha: 0.0),
      palette.baseColor.withValues(alpha: bottomAlpha),
    ],
    stops: const <double>[0.66, 1.0],
  ).createShader(bounds);
  canvas.drawRect(bounds, paintBuffer);

  // 5. 竖向长虹压花玻璃棱纹（单次 TileMode.repeated 柔光剖面，与 Shader 14..28dp 舒展棱宽严格同步）
  final double ribWidth = (size.width / 28.0).clamp(14.0, 28.0);
  final double grooveAlpha = (ui.lerpDouble(0.085, 0.055, lf) ?? 0.07) * alpha;
  final double specAlpha = (ui.lerpDouble(0.045, 0.16, lf) ?? 0.10) * alpha;
  final double midShadeAlpha = (ui.lerpDouble(0.025, 0.020, lf) ?? 0.022) * alpha;

  final Rect singleRibRect = Rect.fromLTWH(0, 0, ribWidth, size.height);
  paintBuffer.shader = LinearGradient(
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
    tileMode: TileMode.repeated,
    colors: <Color>[
      palette.grooveInk.withValues(alpha: grooveAlpha),
      Colors.transparent,
      palette.specularColor.withValues(alpha: specAlpha),
      palette.specularColor.withValues(alpha: specAlpha * 0.26),
      palette.grooveInk.withValues(alpha: midShadeAlpha),
      palette.grooveInk.withValues(alpha: grooveAlpha),
    ],
    stops: const <double>[0.0, 0.14, 0.28, 0.54, 0.82, 1.0],
  ).createShader(singleRibRect);
  canvas.drawRect(bounds, paintBuffer);

  // 6. 极淡顶部受光漫射，收束整体通透纵深
  final double topWashAlpha = (ui.lerpDouble(0.030, 0.050, lf) ?? 0.040) * alpha;
  paintBuffer.shader = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[
      palette.specularColor.withValues(alpha: topWashAlpha),
      Colors.transparent,
    ],
    stops: const <double>[0.0, 0.30],
  ).createShader(bounds);
  canvas.drawRect(bounds, paintBuffer);
}
