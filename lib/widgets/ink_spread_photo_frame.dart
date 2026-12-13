import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/photo_palette_extractor.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../utils/shader_warmup_service.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';

/// 水墨柔雾晕染画框的当前实际渲染路径。
enum InkSpreadRenderMode {
  /// 离线 GLSL 片元着色器（有机 FBM 水墨柔边遮罩 + 边缘柔雾与克制光学透镜折射）。
  glslInkShader,

  /// 无 Shader / 着色器加载或运行失败时的纯 Flutter 柔边多段径向遮罩降级路径。
  radialMistFallback,

  /// 系统开启「减少动态效果（reduceMotion）」时的简洁低动效交叉淡入路径。
  reducedMotionFade,
}

/// 可注入的片元着色器加载器类型（生产默认 `ui.FragmentProgram.fromAsset`，测试可模拟加载失败）。
typedef InkShaderProgramLoader =
    Future<ui.FragmentProgram> Function(String assetPath);

/// 回忆剧场「水墨柔雾晕染」切图画框（V11.4 模块 D / 方案 17）：
/// - 新照片从触点方向（或自动播放优雅交替边缘）沿有机噪声水墨边界平滑晕开（默认 740ms）；
/// - 边界叠加极克制的烟墨柔雾与柔焦透镜折射亮脊，无廉价硬圆与锯齿；
/// - 精装相纸画框背后环境光晕同步根据旧/新照片主色 `Color.lerp` 柔和渐变过渡（零 `ImageFiltered` / 零 `BackdropFilter`）；
/// - 内置三级防崩溃优雅降级（GLSL Shader → 柔边多段径向 `ShaderMask` → `reduceMotion` 轻量 `FadeTransition`）；
/// - 严格清理 `AnimationController` 与全部 `FragmentShader` 资源，支持快速连切零内存泄漏。
class InkSpreadPhotoFrame extends StatefulWidget {
  const InkSpreadPhotoFrame({
    super.key,
    required this.photoKey,
    required this.child,
    required this.ambientColor,
    required this.themePack,
    this.adaptiveTheme,
    this.transitionOrigin = const Offset(0.90, 0.50),
    this.transitionSeed = 0,
    this.transitionDuration = defaultTransitionDuration,
    this.outerRadius = 22.0,
    this.paperBorderWidth = 8.0,
    this.glowSpread = 42.0,
    this.richGlow = false,
    this.showNavigationPills = true,
    this.canGoPrevious = false,
    this.canGoNext = false,
    this.onPrevious,
    this.onNext,
    this.navigationPillOpacity = 1.0,
    this.compactNavigationPills = false,
    this.disableShaderForTesting = false,
    this.shaderProgramLoader,
    this.onRenderModeChanged,
  });

  /// 离线 GLSL 片元着色器资源路径。
  static const String shaderAssetPath = 'shaders/ink_spread_transition.frag';

  /// 水墨晕染默认过渡时长（规格要求 650~820ms）。
  static const Duration defaultTransitionDuration = Duration(milliseconds: 740);

  /// 自动播放时的 4 组优雅交替边缘晕染起点。
  static const List<Offset> _autoOrigins = <Offset>[
    Offset(0.88, 0.44),
    Offset(0.12, 0.56),
    Offset(0.84, 0.62),
    Offset(0.16, 0.38),
  ];

  /// 返回自动轮播第 [step] 步的优雅交替晕染归一化起点。
  static Offset autoOriginForStep(int step) {
    final int idx = step.abs() % _autoOrigins.length;
    return _autoOrigins[idx];
  }

  /// 为指定照片解析并按深浅 [GalleryThemePack] 校正后的环境背光主色。
  static Color resolveAmbientColor(
    PhotoItem photo, {
    required GalleryThemePack themePack,
  }) {
    final ExtractedPhotoPalette? cached = PhotoPaletteExtractor.cachedFor(
      photo.assetPath,
    );
    Color base = photo.highlightAuraColor;
    if (cached != null) {
      base = _parseHexOrFallback(cached.highlightHex, base);
      final HSLColor hslCheck = HSLColor.fromColor(base);
      if (hslCheck.saturation < 0.14) {
        base = _parseHexOrFallback(cached.primaryHex, photo.primaryAuraColor);
      }
    } else {
      final HSLColor hiHsl = HSLColor.fromColor(photo.highlightAuraColor);
      if (hiHsl.saturation < 0.14) {
        final HSLColor priHsl = HSLColor.fromColor(photo.primaryAuraColor);
        base = priHsl.saturation >= hiHsl.saturation
            ? photo.primaryAuraColor
            : photo.ambientColor;
      }
    }

    final HSLColor hsl = HSLColor.fromColor(base.withValues(alpha: 1.0));
    if (!themePack.isDark) {
      // 浅色主题：低饱和清透莫兰迪环境晕光，守住纯白相纸与极净画布的高级呼吸感
      return hsl
          .withSaturation(hsl.saturation.clamp(0.24, 0.54))
          .withLightness(hsl.lightness.clamp(0.66, 0.82))
          .toColor();
    }
    // 深色主题：温润暗房背光，绝不荧光刺眼
    return hsl
        .withSaturation(hsl.saturation.clamp(0.26, 0.56))
        .withLightness(hsl.lightness.clamp(0.32, 0.52))
        .toColor();
  }

  static Color _parseHexOrFallback(String hex, Color fallback) {
    final String cleaned = hex.replaceFirst('#', '').trim();
    if (cleaned.length == 6) {
      final int? parsed = int.tryParse('FF$cleaned', radix: 16);
      if (parsed != null) {
        return Color(parsed);
      }
    }
    return fallback;
  }

  /// 仅供单元测试在用例间重置全局着色器缓存。
  @visibleForTesting
  static void resetShaderCacheForTesting() {
    _InkSpreadPhotoFrameState._cachedProgram = null;
    _InkSpreadPhotoFrameState._loadFailed = false;
  }

  final Object photoKey;
  final Widget child;
  final Color ambientColor;
  final GalleryThemePack themePack;
  final AdaptivePhotoTheme? adaptiveTheme;
  final Offset transitionOrigin;
  final int transitionSeed;
  final Duration transitionDuration;
  final double outerRadius;
  final double paperBorderWidth;
  final double glowSpread;
  final bool richGlow;
  final bool showNavigationPills;
  final bool canGoPrevious;
  final bool canGoNext;
  final void Function(Offset normalizedOrigin)? onPrevious;
  final void Function(Offset normalizedOrigin)? onNext;
  final double navigationPillOpacity;
  final bool compactNavigationPills;
  final bool disableShaderForTesting;
  final InkShaderProgramLoader? shaderProgramLoader;
  final ValueChanged<InkSpreadRenderMode>? onRenderModeChanged;

  @override
  State<InkSpreadPhotoFrame> createState() => _InkSpreadPhotoFrameState();
}

class _InkSpreadPhotoFrameState extends State<InkSpreadPhotoFrame>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static ui.FragmentProgram? _cachedProgram;
  static bool _loadFailed = false;

  static const Curve _inkSpreadCurve = Cubic(0.22, 0.86, 0.32, 1.0);

  late final AnimationController _transitionCtrl;
  late final CurvedAnimation _curvedTransition;
  late final Animation<double> _glslLensScale;
  late final Animation<double> _fallbackLensScale;
  final Paint _edgeShaderPaint = Paint();
  final Paint _fallbackEdgePaint = Paint()..style = PaintingStyle.stroke;
  final Paint _ambientHaloPaint = Paint();

  ui.FragmentShader? _maskShader;
  ui.FragmentShader? _edgeShader;
  bool _shaderRuntimeFailed = false;
  bool _disposed = false;

  late Object _activePhotoKey;
  late Widget _activeChild;
  Widget? _outgoingChild;
  late Color _fromAmbientColor;
  late Color _toAmbientColor;
  late Offset _activeOrigin;
  late double _activeSeed;
  InkSpreadRenderMode? _lastReportedMode;

  bool get _usesGlobalCache =>
      widget.shaderProgramLoader == null && !widget.disableShaderForTesting;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _activePhotoKey = widget.photoKey;
    _activeChild = widget.child;
    _fromAmbientColor = widget.ambientColor;
    _toAmbientColor = widget.ambientColor;
    _activeOrigin = _clampOrigin(widget.transitionOrigin);
    _activeSeed = _normalizeSeed(widget.transitionSeed);

    _transitionCtrl = AnimationController(
      vsync: this,
      duration: widget.transitionDuration,
      value: 1.0,
    )..addStatusListener(_onTransitionStatus);
    _curvedTransition = CurvedAnimation(
      parent: _transitionCtrl,
      curve: _inkSpreadCurve,
    );
    _glslLensScale = Tween<double>(
      begin: 1.020,
      end: 1.0,
    ).animate(_curvedTransition);
    _fallbackLensScale = Tween<double>(
      begin: 1.014,
      end: 1.0,
    ).animate(_curvedTransition);

    _initShaders();
  }

  @override
  void didChangeAppLifecycleState(ui.AppLifecycleState state) {
    final bool isBackground =
        state == ui.AppLifecycleState.inactive ||
        state == ui.AppLifecycleState.hidden ||
        state == ui.AppLifecycleState.paused ||
        state == ui.AppLifecycleState.detached;
    if (!isBackground || _disposed || !mounted) {
      return;
    }
    if (_transitionCtrl.isAnimating || _outgoingChild != null) {
      _transitionCtrl.stop();
      _transitionCtrl.value = 1.0;
      setState(() {
        _outgoingChild = null;
        _fromAmbientColor = _toAmbientColor;
      });
    }
  }

  Offset _clampOrigin(Offset raw) {
    final double x = raw.dx.isFinite ? raw.dx.clamp(0.0, 1.0) : 0.90;
    final double y = raw.dy.isFinite ? raw.dy.clamp(0.0, 1.0) : 0.50;
    return Offset(x, y);
  }

  double _normalizeSeed(int seed) => (seed.abs() % 64).toDouble() + 1.37;

  Future<void> _initShaders() async {
    if (widget.disableShaderForTesting) {
      return;
    }
    if (_usesGlobalCache && _loadFailed) {
      return;
    }
    try {
      final ui.FragmentProgram program;
      if (_usesGlobalCache && _cachedProgram != null) {
        program = _cachedProgram!;
      } else if (_usesGlobalCache) {
        final ui.FragmentProgram? loaded =
            ShaderWarmupService.cachedProgram(
              InkSpreadPhotoFrame.shaderAssetPath,
            ) ??
            await ShaderWarmupService.loadOrGet(
              InkSpreadPhotoFrame.shaderAssetPath,
            );
        if (loaded == null) {
          _loadFailed = true;
          if (mounted && !_disposed) {
            setState(() {
              _shaderRuntimeFailed = true;
            });
          }
          return;
        }
        _cachedProgram = loaded;
        program = loaded;
      } else {
        final InkShaderProgramLoader loader =
            widget.shaderProgramLoader ?? ui.FragmentProgram.fromAsset;
        program = await loader(InkSpreadPhotoFrame.shaderAssetPath);
      }

      if (!mounted || _disposed) {
        return;
      }

      final ui.FragmentShader nextMask = program.fragmentShader();
      final ui.FragmentShader nextEdge = program.fragmentShader();

      if (!mounted || _disposed) {
        nextMask.dispose();
        nextEdge.dispose();
        return;
      }

      _disposeShaders();
      setState(() {
        _maskShader = nextMask;
        _edgeShader = nextEdge;
        _shaderRuntimeFailed = false;
      });
    } catch (_) {
      if (_usesGlobalCache) {
        _loadFailed = true;
      }
      if (mounted && !_disposed) {
        setState(() {
          _shaderRuntimeFailed = true;
        });
      }
    }
  }

  void _disposeShaders() {
    _maskShader?.dispose();
    _maskShader = null;
    _edgeShader?.dispose();
    _edgeShader = null;
  }

  void _handleShaderRuntimeError() {
    if (_disposed || _shaderRuntimeFailed) {
      return;
    }
    _shaderRuntimeFailed = true;
    if (_usesGlobalCache) {
      _loadFailed = true;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _disposed) {
        return;
      }
      setState(() {
        _disposeShaders();
      });
    });
  }

  void _onTransitionStatus(AnimationStatus status) {
    if (_disposed || !mounted) {
      return;
    }
    if (status == AnimationStatus.completed && _outgoingChild != null) {
      setState(() {
        _outgoingChild = null;
        _fromAmbientColor = _toAmbientColor;
      });
    }
  }

  double _readEasedProgress() {
    if (_outgoingChild == null) {
      return 1.0;
    }
    return _inkSpreadCurve.transform(_transitionCtrl.value.clamp(0.0, 1.0));
  }

  Color _currentAmbientColor() {
    final double t = _readEasedProgress();
    return Color.lerp(_fromAmbientColor, _toAmbientColor, t) ??
        _toAmbientColor;
  }

  @override
  void didUpdateWidget(covariant InkSpreadPhotoFrame oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.disableShaderForTesting != widget.disableShaderForTesting ||
        oldWidget.shaderProgramLoader != widget.shaderProgramLoader) {
      if (widget.disableShaderForTesting) {
        _disposeShaders();
      } else if (_maskShader == null && !_shaderRuntimeFailed) {
        unawaited(_initShaders());
      }
    }

    if (widget.photoKey != _activePhotoKey) {
      final bool reduceMotion = AppMotion.reduceMotionOf(context);
      final Color currentGlow = _currentAmbientColor();
      _fromAmbientColor = currentGlow;
      _toAmbientColor = widget.ambientColor;
      _outgoingChild = _activeChild;
      _activeChild = widget.child;
      _activePhotoKey = widget.photoKey;
      _activeOrigin = _clampOrigin(widget.transitionOrigin);
      _activeSeed = _normalizeSeed(widget.transitionSeed);

      final Duration effectiveDuration = reduceMotion
          ? AppMotion.reducedMotionFade
          : widget.transitionDuration;

      _transitionCtrl.stop();
      if (effectiveDuration <= Duration.zero) {
        _transitionCtrl.value = 1.0;
        _outgoingChild = null;
        _fromAmbientColor = _toAmbientColor;
      } else {
        _transitionCtrl.duration = effectiveDuration;
        unawaited(_transitionCtrl.forward(from: 0.0));
      }
    } else {
      // 同帧内同步更新子树（例如实况纹理首帧、暂停态或主题切换）
      _activeChild = widget.child;
      if (widget.ambientColor != _toAmbientColor) {
        if (_outgoingChild == null) {
          _fromAmbientColor = widget.ambientColor;
          _toAmbientColor = widget.ambientColor;
        } else {
          _toAmbientColor = widget.ambientColor;
        }
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _transitionCtrl.removeStatusListener(_onTransitionStatus);
    _curvedTransition.dispose();
    _transitionCtrl.dispose();
    _disposeShaders();
    super.dispose();
  }

  InkSpreadRenderMode _resolveRenderMode(bool reduceMotion) {
    if (reduceMotion) {
      return InkSpreadRenderMode.reducedMotionFade;
    }
    if (!widget.disableShaderForTesting &&
        !_shaderRuntimeFailed &&
        _maskShader != null &&
        _edgeShader != null) {
      return InkSpreadRenderMode.glslInkShader;
    }
    return InkSpreadRenderMode.radialMistFallback;
  }

  void _notifyRenderModeIfNeeded(InkSpreadRenderMode mode) {
    if (_lastReportedMode == mode) {
      return;
    }
    _lastReportedMode = mode;
    final callback = widget.onRenderModeChanged;
    if (callback != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_disposed) {
          callback(mode);
        }
      });
    }
  }

  Color _resolvePaperBorderColor(GalleryThemePack pack) {
    if (!pack.isDark) {
      return pack.paperSurface;
    }
    // 深色暗房精装极细光边：贴近暗房深炭基调，避免厚重死灰塑料边框
    return Color.lerp(pack.surfaceSecondary, pack.paperSurface, 0.28) ??
        pack.surfaceSecondary;
  }

  Widget _buildTransitionContent({
    required InkSpreadRenderMode mode,
    required double innerRadius,
  }) {
    final Widget? outgoing = _outgoingChild;
    if (outgoing == null) {
      return _activeChild;
    }

    if (mode == InkSpreadRenderMode.reducedMotionFade) {
      return Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Positioned.fill(child: outgoing),
          Positioned.fill(
            child: FadeTransition(
              opacity: _transitionCtrl,
              child: _activeChild,
            ),
          ),
        ],
      );
    }

    final Alignment lensAlignment = Alignment(
      _activeOrigin.dx * 2.0 - 1.0,
      _activeOrigin.dy * 2.0 - 1.0,
    );

    if (mode == InkSpreadRenderMode.glslInkShader &&
        _maskShader != null &&
        _edgeShader != null) {
      // 740ms 晕染全程由 RenderObject + CustomPainter(repaint) + ScaleTransition 直接驱动，
      // 彻底消除每帧 Widget 树重建与临时对象分配。
      return Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Positioned.fill(child: outgoing),
          Positioned.fill(
            child: _InkSpreadMaskWidget(
              shader: _maskShader!,
              repaint: _transitionCtrl,
              readProgress: _readEasedProgress,
              readOrigin: () => _activeOrigin,
              readSeed: () => _activeSeed,
              readEdgeTint: _currentAmbientColor,
              isDark: widget.themePack.isDark,
              onShaderRuntimeError: _handleShaderRuntimeError,
              child: ScaleTransition(
                scale: _glslLensScale,
                alignment: lensAlignment,
                child: _activeChild,
              ),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _InkEdgeMistShaderPainter(
                  repaint: _transitionCtrl,
                  shader: _edgeShader!,
                  paintBuffer: _edgeShaderPaint,
                  readProgress: _readEasedProgress,
                  readOrigin: () => _activeOrigin,
                  readSeed: () => _activeSeed,
                  readEdgeTint: _currentAmbientColor,
                  isDark: widget.themePack.isDark,
                  onShaderRuntimeError: _handleShaderRuntimeError,
                ),
              ),
            ),
          ),
        ],
      );
    }

    // 无 Shader / 测试渲染器不支持时的多级降级：柔边径向 ShaderMaskLayer + 轻雾边界光环（同样零每帧重建）
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Positioned.fill(child: outgoing),
        Positioned.fill(
          child: _RadialMistFallbackMaskWidget(
            key: const Key('ink_spread_radial_fallback_mask'),
            repaint: _transitionCtrl,
            readProgress: _readEasedProgress,
            readOrigin: () => _activeOrigin,
            child: ScaleTransition(
              scale: _fallbackLensScale,
              alignment: lensAlignment,
              child: _activeChild,
            ),
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: _RadialMistEdgeFallbackPainter(
                repaint: _transitionCtrl,
                paintBuffer: _fallbackEdgePaint,
                readProgress: _readEasedProgress,
                readOrigin: () => _activeOrigin,
                readEdgeTint: _currentAmbientColor,
                isDark: widget.themePack.isDark,
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final InkSpreadRenderMode mode = _resolveRenderMode(reduceMotion);
    _notifyRenderModeIfNeeded(mode);

    final GalleryThemePack pack = widget.themePack;
    final AdaptivePhotoTheme rimTheme =
        widget.adaptiveTheme ??
        AdaptivePhotoTheme.fromGalleryTheme(
          themeId: pack.id,
          ambientTintEnabled: false,
        );

    final double safeBorder = widget.paperBorderWidth.clamp(0.0, 16.0);
    final double outerRadius = widget.outerRadius.clamp(6.0, 32.0);
    final double innerRadius = math.max(4.0, outerRadius - safeBorder * 0.72);
    final Color paperBg = _resolvePaperBorderColor(pack);

    final double pillSize = widget.compactNavigationPills ? 34.0 : 42.0;
    final double pillInset = widget.compactNavigationPills ? 10.0 : 16.0;
    final double pillOpacity = widget.navigationPillOpacity.clamp(0.0, 1.0);

    return KeyedSubtree(
      key: const Key('ink_spread_photo_frame'),
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.expand,
        children: <Widget>[
          // 1. 相纸画框背后环境色柔光溢散（纯径向渐变合成 + repaint 直驱，零每帧 Widget 重建）
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _InkAmbientHaloPainter(
                  repaint: _transitionCtrl,
                  paintBuffer: _ambientHaloPaint,
                  fromColor: _fromAmbientColor,
                  toColor: _toAmbientColor,
                  readProgress: _readEasedProgress,
                  origin: _activeOrigin,
                  spread: widget.glowSpread,
                  cornerRadius: outerRadius,
                  isDark: pack.isDark,
                  richGlow: widget.richGlow,
                ),
              ),
            ),
          ),

          // 2. 精装相纸白边画框 + 光学顶缘受光细边 + 双层柔光影
          Positioned.fill(
            child: Container(
              decoration: BoxDecoration(
                color: paperBg,
                borderRadius: BorderRadius.circular(outerRadius),
                border: Border.all(
                  color: pack.isDark
                      ? const Color(0x2AF5EFE8)
                      : pack.cardBorder,
                  width: pack.cardBorderWidth,
                ),
                boxShadow: pack.opticalCardShadows(
                  elevation: widget.richGlow ? 1.35 : 1.15,
                ),
              ),
              child: OpticalRimOverlay(
                theme: rimTheme,
                borderRadius: outerRadius,
                strokeWidth: pack.isDark ? 0.8 : 0.7,
                child: Padding(
                  padding: EdgeInsets.all(safeBorder),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(innerRadius),
                    child: RepaintBoundary(
                      child: Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          _buildTransitionContent(
                            mode: mode,
                            innerRadius: innerRadius,
                          ),

                          // 极细相纸内嵌卡口描边，增强精装装裱质感
                          Positioned.fill(
                            child: IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(
                                    innerRadius,
                                  ),
                                  border: Border.all(
                                    color: pack.isDark
                                        ? const Color(0x1EFFFFFF)
                                        : const Color(0x142F2A26),
                                    width: 0.6,
                                  ),
                                ),
                              ),
                            ),
                          ),

                          // 3. 画框内侧左右切图浮丸钮（平板宽幅与移动端优雅响应式）
                          if (widget.showNavigationPills &&
                              pillOpacity > 0.01) ...<Widget>[
                            if (widget.canGoPrevious &&
                                widget.onPrevious != null)
                              Positioned(
                                left: pillInset,
                                top: 0,
                                bottom: 0,
                                child: Center(
                                  child: _InkFrameNavPillButton(
                                    key: const Key('ink_frame_prev_btn'),
                                    tooltip: '上一张回忆',
                                    icon: Icons.chevron_left_rounded,
                                    size: pillSize,
                                    opacity: pillOpacity,
                                    themePack: pack,
                                    reduceMotion: reduceMotion,
                                    onTap: () => widget.onPrevious!(
                                      const Offset(0.08, 0.50),
                                    ),
                                  ),
                                ),
                              ),
                            if (widget.canGoNext && widget.onNext != null)
                              Positioned(
                                right: pillInset,
                                top: 0,
                                bottom: 0,
                                child: Center(
                                  child: _InkFrameNavPillButton(
                                    key: const Key('ink_frame_next_btn'),
                                    tooltip: '下一张回忆',
                                    icon: Icons.chevron_right_rounded,
                                    size: pillSize,
                                    opacity: pillOpacity,
                                    themePack: pack,
                                    reduceMotion: reduceMotion,
                                    onTap: () => widget.onNext!(
                                      const Offset(0.92, 0.50),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 生成无 Shader 降级时使用的柔边多段径向遮罩（平滑无硬圆锯齿，全平台 100% 兼容）。
ui.Shader _createRadialMistFallbackShader(
  Size size,
  double progress,
  Offset origin,
) {
  final double w = math.max(1.0, size.width);
  final double h = math.max(1.0, size.height);
  final Offset center = Offset(origin.dx * w, origin.dy * h);

  final double maxDx = math.max(center.dx, w - center.dx);
  final double maxDy = math.max(center.dy, h - center.dy);
  final double maxRadius = math.max(
    1.0,
    math.sqrt(maxDx * maxDx + maxDy * maxDy),
  );

  final double p = progress.clamp(0.0, 1.0);
  // 留出宽柔雾羽化半径，保证 p=1.0 时四角 100% 实心、p=0.0 时完全透明
  final double outerRadius = math.max(1.0, maxRadius * (0.08 + p * 1.38));
  final double solidStop = ((p * 1.18) - 0.24).clamp(0.0, 0.96);
  final double midStop = (solidStop + 0.14).clamp(solidStop, 0.985);
  final double leadAlpha = p < 0.04 ? (p / 0.04) : 1.0;

  return ui.Gradient.radial(
    center,
    outerRadius,
    <Color>[
      Color.fromRGBO(255, 255, 255, leadAlpha),
      Color.fromRGBO(255, 255, 255, leadAlpha * 0.92),
      Color.fromRGBO(255, 255, 255, leadAlpha * 0.36),
      const Color(0x00FFFFFF),
    ],
    <double>[0.0, solidStop, midStop, 1.0],
  );
}

/// 轻量可脏标 `ShaderMaskLayer` 子类：
/// 允许同一复用 `FragmentShader` 实例在更新 uniform 后显式触发引擎层重新 `addToScene`，
/// 且保持 compositing layer 管线与 `Texture` / `OpacityLayer` / `RepaintBoundary` 100% 兼容。
class _InkShaderMaskLayer extends ShaderMaskLayer {
  void markUniformsDirty() => markNeedsAddToScene();
}

/// 使用基于 `ShaderMaskLayer` 的 compositing `RenderProxyBox` 驱动 GLSL 水墨 `BlendMode.dstIn` 遮罩：
/// - 通过直接监听 `repaint` (`AnimationController`) 触发 `markNeedsPaint`，消除每帧 Widget 树重建；
/// - 通过 `_InkShaderMaskLayer.markUniformsDirty()` 避免同一 `FragmentShader` 引用去重导致动画冻结；
/// - 完整支持子树内嵌 `Texture`（实况照片）、`AnimatedOpacity` 与 `RepaintBoundary` 零崩溃合成；
/// - 更新 uniform 异常时当帧无缝退化为柔边多段径向渐变遮罩。
class _InkSpreadMaskWidget extends SingleChildRenderObjectWidget {
  const _InkSpreadMaskWidget({
    required this.shader,
    required this.repaint,
    required this.readProgress,
    required this.readOrigin,
    required this.readSeed,
    required this.readEdgeTint,
    required this.isDark,
    required this.onShaderRuntimeError,
    super.child,
  });

  final ui.FragmentShader shader;
  final Listenable repaint;
  final double Function() readProgress;
  final Offset Function() readOrigin;
  final double Function() readSeed;
  final Color Function() readEdgeTint;
  final bool isDark;
  final VoidCallback onShaderRuntimeError;

  @override
  _RenderInkSpreadMask createRenderObject(BuildContext context) {
    return _RenderInkSpreadMask(
      shader,
      repaint,
      readProgress,
      readOrigin,
      readSeed,
      readEdgeTint,
      isDark,
      onShaderRuntimeError,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderInkSpreadMask renderObject,
  ) {
    renderObject
      ..shader = shader
      ..repaint = repaint
      ..readProgress = readProgress
      ..readOrigin = readOrigin
      ..readSeed = readSeed
      ..readEdgeTint = readEdgeTint
      ..isDark = isDark
      ..onShaderRuntimeError = onShaderRuntimeError;
  }
}

class _RenderInkSpreadMask extends RenderProxyBox {
  _RenderInkSpreadMask(
    this._shader,
    this._repaint,
    this._readProgress,
    this._readOrigin,
    this._readSeed,
    this._readEdgeTint,
    this._isDark,
    this._onShaderRuntimeError,
  );

  ui.FragmentShader _shader;
  Listenable _repaint;
  double Function() _readProgress;
  Offset Function() _readOrigin;
  double Function() _readSeed;
  Color Function() _readEdgeTint;
  bool _isDark;
  VoidCallback _onShaderRuntimeError;

  @override
  bool get alwaysNeedsCompositing => child != null;

  @override
  ShaderMaskLayer? get layer => super.layer as ShaderMaskLayer?;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _repaint.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _repaint.removeListener(markNeedsPaint);
    super.detach();
  }

  set shader(ui.FragmentShader value) {
    if (_shader != value) {
      _shader = value;
      markNeedsPaint();
    }
  }

  set repaint(Listenable value) {
    if (identical(_repaint, value)) return;
    if (attached) {
      _repaint.removeListener(markNeedsPaint);
    }
    _repaint = value;
    if (attached) {
      _repaint.addListener(markNeedsPaint);
    }
    markNeedsPaint();
  }

  set readProgress(double Function() value) {
    _readProgress = value;
  }

  set readOrigin(Offset Function() value) {
    _readOrigin = value;
  }

  set readSeed(double Function() value) {
    _readSeed = value;
  }

  set readEdgeTint(Color Function() value) {
    _readEdgeTint = value;
  }

  set isDark(bool value) {
    if (_isDark != value) {
      _isDark = value;
      markNeedsPaint();
    }
  }

  set onShaderRuntimeError(VoidCallback value) {
    _onShaderRuntimeError = value;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final RenderBox? child = this.child;
    if (child == null) {
      layer = null;
      return;
    }
    final double progress = _readProgress();
    if (size.isEmpty || progress >= 0.999) {
      layer = null;
      context.paintChild(child, offset);
      return;
    }
    if (progress <= 0.001) {
      layer = null;
      return;
    }

    final Offset origin = _readOrigin();
    final double seed = _readSeed();
    final Color edgeTint = _readEdgeTint();
    ui.Shader activeShader;
    try {
      _shader
        ..setFloat(0, size.width)
        ..setFloat(1, size.height)
        ..setFloat(2, progress)
        ..setFloat(3, origin.dx)
        ..setFloat(4, origin.dy)
        ..setFloat(5, seed)
        ..setFloat(6, 0.0)
        ..setFloat(7, edgeTint.r)
        ..setFloat(8, edgeTint.g)
        ..setFloat(9, edgeTint.b)
        ..setFloat(10, _isDark ? 1.0 : 0.0);
      activeShader = _shader;
    } catch (_) {
      activeShader = _createRadialMistFallbackShader(size, progress, origin);
      _onShaderRuntimeError();
    }

    assert(needsCompositing);
    final _InkShaderMaskLayer maskLayer = (layer is _InkShaderMaskLayer)
        ? layer! as _InkShaderMaskLayer
        : _InkShaderMaskLayer();
    maskLayer
      ..shader = activeShader
      ..maskRect = offset & size
      ..blendMode = BlendMode.dstIn
      ..markUniformsDirty();
    layer = maskLayer;
    context.pushLayer(maskLayer, super.paint, offset);
    assert(() {
      maskLayer.debugCreator = debugCreator;
      return true;
    }());
  }
}

/// 无 Shader 降级路径专用的 `repaint` 直驱柔边径向 `ShaderMaskLayer`（零每帧 Widget 重建）。
class _RadialMistFallbackMaskWidget extends SingleChildRenderObjectWidget {
  const _RadialMistFallbackMaskWidget({
    super.key,
    required this.repaint,
    required this.readProgress,
    required this.readOrigin,
    super.child,
  });

  final Listenable repaint;
  final double Function() readProgress;
  final Offset Function() readOrigin;

  @override
  _RenderRadialMistFallbackMask createRenderObject(BuildContext context) {
    return _RenderRadialMistFallbackMask(repaint, readProgress, readOrigin);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderRadialMistFallbackMask renderObject,
  ) {
    renderObject
      ..repaint = repaint
      ..readProgress = readProgress
      ..readOrigin = readOrigin;
  }
}

class _RenderRadialMistFallbackMask extends RenderProxyBox {
  _RenderRadialMistFallbackMask(
    this._repaint,
    this._readProgress,
    this._readOrigin,
  );

  Listenable _repaint;
  double Function() _readProgress;
  Offset Function() _readOrigin;

  @override
  bool get alwaysNeedsCompositing => child != null;

  @override
  ShaderMaskLayer? get layer => super.layer as ShaderMaskLayer?;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _repaint.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _repaint.removeListener(markNeedsPaint);
    super.detach();
  }

  set repaint(Listenable value) {
    if (identical(_repaint, value)) return;
    if (attached) {
      _repaint.removeListener(markNeedsPaint);
    }
    _repaint = value;
    if (attached) {
      _repaint.addListener(markNeedsPaint);
    }
    markNeedsPaint();
  }

  set readProgress(double Function() value) {
    _readProgress = value;
  }

  set readOrigin(Offset Function() value) {
    _readOrigin = value;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final RenderBox? child = this.child;
    if (child == null) {
      layer = null;
      return;
    }
    final double progress = _readProgress();
    if (size.isEmpty || progress >= 0.999) {
      layer = null;
      context.paintChild(child, offset);
      return;
    }
    if (progress <= 0.001) {
      layer = null;
      return;
    }

    assert(needsCompositing);
    final _InkShaderMaskLayer maskLayer = (layer is _InkShaderMaskLayer)
        ? layer! as _InkShaderMaskLayer
        : _InkShaderMaskLayer();
    maskLayer
      ..shader = _createRadialMistFallbackShader(size, progress, _readOrigin())
      ..maskRect = offset & size
      ..blendMode = BlendMode.dstIn
      ..markUniformsDirty();
    layer = maskLayer;
    context.pushLayer(maskLayer, super.paint, offset);
    assert(() {
      maskLayer.debugCreator = debugCreator;
      return true;
    }());
  }
}

/// 水墨边界柔雾霭 + 极克制光学透镜折射亮脊（GLSL 模式 1，由 `repaint` 直驱零重建）。
class _InkEdgeMistShaderPainter extends CustomPainter {
  const _InkEdgeMistShaderPainter({
    required Listenable repaint,
    required this.shader,
    required this.paintBuffer,
    required this.readProgress,
    required this.readOrigin,
    required this.readSeed,
    required this.readEdgeTint,
    required this.isDark,
    required this.onShaderRuntimeError,
  }) : super(repaint: repaint);

  final ui.FragmentShader shader;
  final Paint paintBuffer;
  final double Function() readProgress;
  final Offset Function() readOrigin;
  final double Function() readSeed;
  final Color Function() readEdgeTint;
  final bool isDark;
  final VoidCallback onShaderRuntimeError;

  @override
  void paint(Canvas canvas, Size size) {
    final double progress = readProgress();
    if (size.isEmpty || progress <= 0.01 || progress >= 0.99) {
      return;
    }
    final Offset origin = readOrigin();
    final double seed = readSeed();
    final Color edgeTint = readEdgeTint();
    try {
      shader
        ..setFloat(0, size.width)
        ..setFloat(1, size.height)
        ..setFloat(2, progress)
        ..setFloat(3, origin.dx)
        ..setFloat(4, origin.dy)
        ..setFloat(5, seed)
        ..setFloat(6, 1.0)
        ..setFloat(7, edgeTint.r)
        ..setFloat(8, edgeTint.g)
        ..setFloat(9, edgeTint.b)
        ..setFloat(10, isDark ? 1.0 : 0.0);

      paintBuffer.shader = shader;
      canvas.drawRect(Offset.zero & size, paintBuffer);
    } catch (_) {
      onShaderRuntimeError();
    }
  }

  @override
  bool shouldRepaint(covariant _InkEdgeMistShaderPainter oldDelegate) {
    return oldDelegate.shader != shader || oldDelegate.isDark != isDark;
  }
}

/// 无 Shader 降级路径下的极轻边界柔雾光环（由 `repaint` 直驱零重建）。
class _RadialMistEdgeFallbackPainter extends CustomPainter {
  const _RadialMistEdgeFallbackPainter({
    required Listenable repaint,
    required this.paintBuffer,
    required this.readProgress,
    required this.readOrigin,
    required this.readEdgeTint,
    required this.isDark,
  }) : super(repaint: repaint);

  final Paint paintBuffer;
  final double Function() readProgress;
  final Offset Function() readOrigin;
  final Color Function() readEdgeTint;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final double progress = readProgress();
    if (size.isEmpty || progress <= 0.02 || progress >= 0.98) {
      return;
    }
    final double env = math.sin(progress * math.pi).clamp(0.0, 1.0);
    if (env <= 0.02) {
      return;
    }
    final Offset origin = readOrigin();
    final Color edgeTint = readEdgeTint();
    final Offset center = Offset(origin.dx * size.width, origin.dy * size.height);
    final double maxDx = math.max(center.dx, size.width - center.dx);
    final double maxDy = math.max(center.dy, size.height - center.dy);
    final double maxR = math.max(1.0, math.sqrt(maxDx * maxDx + maxDy * maxDy));
    final double ringRadius = maxR * (0.06 + progress * 1.16);
    final double band = math.max(18.0, maxR * 0.14);

    final Color mistColor = isDark
        ? Color.lerp(edgeTint, const Color(0xFFF6F2EA), 0.35)!
        : Color.lerp(const Color(0xFFFFFDF9), edgeTint, 0.28)!;

    paintBuffer
      ..style = PaintingStyle.stroke
      ..strokeWidth = band
      ..shader = ui.Gradient.radial(
        center,
        ringRadius + band * 0.5,
        <Color>[
          Colors.transparent,
          mistColor.withValues(alpha: (isDark ? 0.14 : 0.18) * env),
          Colors.transparent,
        ],
        <double>[
          ((ringRadius - band * 0.5) / (ringRadius + band * 0.5)).clamp(
            0.0,
            0.96,
          ),
          (ringRadius / (ringRadius + band * 0.5)).clamp(0.02, 0.98),
          1.0,
        ],
      );

    canvas.drawCircle(center, ringRadius, paintBuffer);
  }

  @override
  bool shouldRepaint(covariant _RadialMistEdgeFallbackPainter oldDelegate) {
    return oldDelegate.isDark != isDark;
  }
}

/// 画框背后柔和环境色光晕（纯径向渐变合成 + `repaint` 直驱，零模糊滤镜，过渡期间自然呈现旧/新双侧色彩交融）。
class _InkAmbientHaloPainter extends CustomPainter {
  const _InkAmbientHaloPainter({
    required Listenable repaint,
    required this.paintBuffer,
    required this.fromColor,
    required this.toColor,
    required this.readProgress,
    required this.origin,
    required this.spread,
    required this.cornerRadius,
    required this.isDark,
    required this.richGlow,
  }) : super(repaint: repaint);

  final Paint paintBuffer;
  final Color fromColor;
  final Color toColor;
  final double Function() readProgress;
  final Offset origin;
  final double spread;
  final double cornerRadius;
  final bool isDark;
  final bool richGlow;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || spread <= 1.0) {
      return;
    }

    final double t = readProgress().clamp(0.0, 1.0);
    final Color blended = Color.lerp(fromColor, toColor, t) ?? toColor;
    final Color leadingColor =
        Color.lerp(fromColor, toColor, (t * 1.25).clamp(0.0, 1.0)) ?? toColor;
    final Color trailingColor =
        Color.lerp(fromColor, toColor, (t * 0.52).clamp(0.0, 1.0)) ?? blended;

    final double baseAlpha = isDark
        ? (richGlow ? 0.24 : 0.18)
        : (richGlow ? 0.28 : 0.22);

    final Offset center = Offset(size.width * 0.5, size.height * 0.5);

    // 1. 真椭圆高斯衰减背光（canvas.scale 使径向渐变 1.0 边界与椭圆 100% 贴合，零灰圆盘硬轮廓）
    final double rx = size.width * 0.86 + spread * 1.35;
    final double ry = size.height * 0.86 + spread * 1.35;
    _drawGaussianEllipticalHalo(
      canvas: canvas,
      center: center,
      rx: rx,
      ry: ry,
      color: blended,
      peakAlpha: baseAlpha,
    );

    // 2. 新图晕染起点侧的轻柔色温溢散（同样采用真椭圆渐隐至 0.0，避免偏心圆硬截断）
    final Offset leadAnchor = Offset(
      size.width * (0.24 + origin.dx * 0.52),
      size.height * (0.28 + origin.dy * 0.44),
    );
    final double sideRx = size.width * 0.68 + spread * 1.15;
    final double sideRy = size.height * 0.68 + spread * 1.15;
    _drawGaussianEllipticalHalo(
      canvas: canvas,
      center: leadAnchor,
      rx: sideRx,
      ry: sideRy,
      color: leadingColor,
      peakAlpha: baseAlpha * (t < 0.995 ? 0.62 : 0.34),
    );

    // 3. 过渡中对侧保留渐隐旧图余韵，过渡完成后与新图主色融为一体
    if (t < 0.995 && fromColor != toColor) {
      final Offset trailAnchor = Offset(
        size.width * (0.24 + (1.0 - origin.dx) * 0.52),
        size.height * (0.28 + (1.0 - origin.dy) * 0.44),
      );
      final double fadeOut = (1.0 - t * 0.70).clamp(0.0, 1.0);
      _drawGaussianEllipticalHalo(
        canvas: canvas,
        center: trailAnchor,
        rx: sideRx,
        ry: sideRy,
        color: trailingColor,
        peakAlpha: baseAlpha * 0.56 * fadeOut,
      );
    }
  }

  void _drawGaussianEllipticalHalo({
    required Canvas canvas,
    required Offset center,
    required double rx,
    required double ry,
    required Color color,
    required double peakAlpha,
  }) {
    if (rx <= 1.0 || ry <= 1.0 || peakAlpha <= 0.002) {
      return;
    }
    const double unitRadius = 100.0;
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.scale(rx / unitRadius, ry / unitRadius);
    paintBuffer.shader = ui.Gradient.radial(
      Offset.zero,
      unitRadius,
      <Color>[
        color.withValues(alpha: peakAlpha),
        color.withValues(alpha: peakAlpha * 0.64),
        color.withValues(alpha: peakAlpha * 0.28),
        color.withValues(alpha: peakAlpha * 0.08),
        color.withValues(alpha: 0.0),
      ],
      const <double>[0.0, 0.30, 0.58, 0.82, 1.0],
    );
    canvas.drawCircle(Offset.zero, unitRadius, paintBuffer);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _InkAmbientHaloPainter oldDelegate) {
    return oldDelegate.fromColor != fromColor ||
        oldDelegate.toColor != toColor ||
        oldDelegate.origin != origin ||
        oldDelegate.spread != spread ||
        oldDelegate.isDark != isDark ||
        oldDelegate.richGlow != richGlow;
  }
}

/// 画框内侧极净圆形切图浮丸钮。
class _InkFrameNavPillButton extends StatelessWidget {
  const _InkFrameNavPillButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.size,
    required this.opacity,
    required this.themePack,
    required this.reduceMotion,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final double size;
  final double opacity;
  final GalleryThemePack themePack;
  final bool reduceMotion;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color fill = themePack.isDark
        ? themePack.glassFillElevated.withValues(alpha: 0.88)
        : themePack.glassFillElevated.withValues(alpha: 0.96);
    final Color iconColor = themePack.textPrimary;
    final Color borderColor = themePack.isDark
        ? const Color(0x28F5EFE8)
        : themePack.cardBorder;

    return AnimatedOpacity(
      opacity: opacity,
      duration: Duration(milliseconds: reduceMotion ? 0 : 220),
      curve: Curves.easeOutCubic,
      child: Tooltip(
        message: tooltip,
        child: Semantics(
          button: true,
          label: tooltip,
          child: SpringPressable(
            onTap: onTap,
            borderRadius: 999,
            rippleColor: themePack.accent,
            hapticCue: 'light_tap',
            child: Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: fill,
                border: Border.all(
                  color: borderColor,
                  width: themePack.cardBorderWidth,
                ),
                boxShadow: themePack.opticalCardShadows(
                  compact: true,
                  elevation: 0.9,
                ),
              ),
              alignment: Alignment.center,
              child: Icon(
                icon,
                size: size * 0.52,
                color: iconColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
