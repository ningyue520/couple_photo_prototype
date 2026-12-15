import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../services/tilt_sensor_service.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_window_spec.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../../widgets/album_cover_crop_sheet.dart';
import '../../widgets/card_swap_stack.dart';
import '../../widgets/framed_photo_shell.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/optical_surface_card.dart';
import '../../widgets/spring_pressable.dart';

/// 分类空画廊引导状态：默认包裹随五套主题换装的实体空白装裱卡 [HomeEmptyGalleryCard]，
/// 亦支持各视觉分支注入专属桌面/陈列空态场景 [customBody]。
class HomeEmptyCategoryState extends StatelessWidget {
  const HomeEmptyCategoryState({
    super.key,
    required this.category,
    required this.theme,
    required this.safeBottom,
    required this.onCreateAlbum,
    this.customBody,
  });

  final String category;
  final AdaptivePhotoTheme theme;
  final double safeBottom;
  final VoidCallback onCreateAlbum;
  final Widget? customBody;

  @override
  Widget build(BuildContext context) {
    final AppWindowSpec windowSpec = AppWindowSpec.of(context);
    final EdgeInsets mediaPad = MediaQuery.paddingOf(context);
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final bool compactHorizontal = windowSpec.width <= 340.0;
    final bool compactVertical =
        windowSpec.isCompactHeight ||
        windowSpec.height < 620.0 ||
        (compactHorizontal && textScale >= 1.25);
    final double safeLeft = windowSpec.useLeftNavRail ? 0.0 : mediaPad.left;
    final double safeRight = mediaPad.right;
    final double hPad = compactHorizontal ? 14.0 : 24.0;
    final double topPad = compactVertical ? 4.0 : 8.0;
    final double bottomPad = windowSpec.useLeftNavRail
        ? safeBottom + 24.0
        : (compactVertical ? safeBottom + 76.0 : safeBottom + 104.0);
    final Widget content = customBody ??
        Padding(
          padding: EdgeInsets.fromLTRB(
            hPad + safeLeft,
            topPad,
            hPad + safeRight,
            bottomPad,
          ),
          child: Center(
            child: HomeEmptyGalleryCard(
              category: category,
              theme: theme,
              onCreateAlbum: onCreateAlbum,
            ),
          ),
        );
    // 已处于外层纵向 CustomScrollView(SliverFillRemaining) 内时复用外层滚动，避免双 Scrollable 冲突；
    // 独立嵌入固定高度容器时自动套 SingleChildScrollView 防止极小屏遇手势条溢出。
    if (Scrollable.maybeOf(context, axis: Axis.vertical) != null) {
      return content;
    }
    return SingleChildScrollView(
      primary: false,
      physics: const BouncingScrollPhysics(),
      child: content,
    );
  }
}

/// V11.2 极净纯色空白浮卡引导（图 3 深色空态精修）：
/// - 统一为温润纸感 / 暖炭圆角浮卡 + OpticalRimOverlay 微距受光边 + 双层柔弥散影；
/// - 平板扩宽至 420dp，空态画窗升级至 116–132dp 配主色径向柔光晕与极细双相框重叠矢量徽章；
/// - CTA 升级标准柔和圆胶囊。
class HomeEmptyGalleryCard extends StatelessWidget {
  const HomeEmptyGalleryCard({
    super.key,
    required this.category,
    required this.theme,
    required this.onCreateAlbum,
  });

  final String category;
  final AdaptivePhotoTheme theme;
  final VoidCallback onCreateAlbum;

  @override
  Widget build(BuildContext context) {
    final AppWindowSpec windowSpec = AppWindowSpec.of(context);
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final bool compactLandscape =
        windowSpec.isCompactHeight && windowSpec.width >= 480.0;
    final bool compactVertical =
        windowSpec.isCompactHeight ||
        windowSpec.height < 620.0 ||
        (windowSpec.width <= 340.0 && textScale >= 1.25);
    final pack = theme.pack;
    final Duration switchDuration = pack.effectiveSwitchDuration(context);
    final Color shadowInk = pack.opticalShadowInk;
    final double cardMaxWidth = windowSpec.isTabletDevice
        ? 420.0
        : (compactLandscape
              ? 440.0
              : (windowSpec.isPhoneLandscape ? 380.0 : 320.0));
    final double showcaseHeight = compactVertical
        ? (textScale >= 1.3 ? 58.0 : 78.0)
        : (windowSpec.isTabletDevice ? 132.0 : 118.0);
    final double badgeSize = windowSpec.isTabletDevice
        ? 64.0
        : (compactLandscape
              ? 48.0
              : (compactVertical && textScale >= 1.3 ? 42.0 : 58.0));
    final double outerPad = windowSpec.isTabletDevice
        ? 22.0
        : (compactLandscape ? 12.0 : (compactVertical ? 14.0 : 18.0));

    final List<BoxShadow> shadows = pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : <BoxShadow>[
            BoxShadow(
              color: shadowInk.withValues(
                alpha: (theme.isLight ? 0.055 : 0.28) * pack.shadowStrength,
              ),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
            BoxShadow(
              color: shadowInk.withValues(
                alpha: (theme.isLight ? 0.06 : 0.22) * pack.shadowStrength,
              ),
              blurRadius: 24,
              offset: const Offset(0, 12),
            ),
          ];

    Widget buildShowcase({required double width, required double height}) {
      return Container(
        width: width,
        height: height,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(pack.photoRadius),
          color: theme.isLight
              ? theme.surfaceSecondary.withValues(alpha: 0.58)
              : Color.lerp(
                  theme.surfaceSecondary,
                  theme.paperFrameBg,
                  0.35,
                ),
          border: Border.all(
            color: theme.isLight
                ? theme.cardBorderColor.withValues(alpha: 0.55)
                : theme.accent.withValues(alpha: 0.16),
            width: 0.6,
          ),
        ),
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            // 柔光主色径向光晕，彻底告别深色空态灰炭糊成一片
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(pack.photoRadius),
                  gradient: RadialGradient(
                    center: Alignment.center,
                    radius: 0.78,
                    colors: <Color>[
                      theme.accent.withValues(
                        alpha: theme.isLight ? 0.16 : 0.24,
                      ),
                      theme.accent.withValues(
                        alpha: theme.isLight ? 0.04 : 0.07,
                      ),
                      Colors.transparent,
                    ],
                    stops: const <double>[0.0, 0.52, 1.0],
                  ),
                ),
              ),
            ),
            // 极细双相框重叠矢量徽章
            Container(
              width: badgeSize,
              height: badgeSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: theme.isLight
                    ? theme.paperFrameBg.withValues(alpha: 0.92)
                    : theme.paperFrameBg.withValues(alpha: 0.82),
                border: Border.all(
                  color: theme.accent.withValues(
                    alpha: theme.isLight ? 0.24 : 0.34,
                  ),
                  width: 0.75,
                ),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: theme.accent.withValues(
                      alpha: theme.isLight ? 0.10 : 0.18,
                    ),
                    blurRadius: 16,
                    spreadRadius: 1,
                  ),
                ],
              ),
              child: CustomPaint(
                painter: _EmptyDoubleFrameBadgePainter(
                  strokeColor: theme.isLight
                      ? theme.textPrimary.withValues(alpha: 0.78)
                      : theme.textPrimary.withValues(alpha: 0.88),
                  accentColor: theme.accent,
                ),
              ),
            ),
          ],
        ),
      );
    }

    final Widget ctaButton = SpringPressable(
      onTap: onCreateAlbum,
      borderRadius: 999,
      rippleColor: theme.accent,
      child: AnimatedContainer(
        duration: switchDuration,
        curve: pack.switchCurve,
        constraints: const BoxConstraints(minHeight: 40),
        padding: EdgeInsets.symmetric(
          horizontal: windowSpec.isTabletDevice
              ? 26
              : (compactVertical ? 16 : 22),
          vertical: compactVertical ? 8.0 : 10.5,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: theme.controlActiveBg,
        ),
        child: Text(
          category == '全部' ? '创建第一本相册' : '创建「$category」相册',
          textAlign: TextAlign.center,
          style: ThemeTypography.bodyStyle(
            color: theme.controlActiveFg,
            fontSize: 13.4,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );

    final Widget titleText = Text(
      category == '全部' ? '私人画廊还是空的' : '「$category」里还没有相册',
      textAlign: compactLandscape ? TextAlign.left : TextAlign.center,
      maxLines: compactLandscape ? 1 : (compactVertical ? 2 : null),
      overflow: compactVertical ? TextOverflow.ellipsis : TextOverflow.visible,
      style: ThemeTypography.sectionHeadingStyle(
        color: theme.textPrimary,
        fontSize: windowSpec.isTabletDevice ? 17.0 : 16.0,
        fontWeight: FontWeight.w600,
      ),
    );

    final Widget subtitleText = Text(
      category == '全部'
          ? '新建第一本专属影集，把合照与日常装裱进相纸'
          : '新建一本专属影集，把合照与风景按主题收进画廊',
      textAlign: compactLandscape ? TextAlign.left : TextAlign.center,
      maxLines: compactVertical ? 2 : null,
      overflow: compactVertical ? TextOverflow.ellipsis : TextOverflow.visible,
      style: ThemeTypography.metaStyle(
        color: theme.textSecondary,
        fontSize: windowSpec.isTabletDevice ? 12.8 : 12.2,
        height: compactVertical ? 1.35 : 1.48,
      ),
    );

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: cardMaxWidth),
      child: OpticalRimOverlay(
        theme: theme,
        borderRadius: pack.cardRadius,
        inset: 0.6,
        child: AnimatedContainer(
          duration: switchDuration,
          curve: pack.switchCurve,
          padding: EdgeInsets.fromLTRB(
            outerPad,
            outerPad,
            outerPad,
            compactVertical ? outerPad : outerPad + 2,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(pack.cardRadius),
            color: theme.paperFrameBg,
            border: Border.all(
              color: theme.cardBorderColor,
              width: pack.cardBorderWidth,
            ),
            boxShadow: shadows,
          ),
          child: compactLandscape
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    buildShowcase(width: 84.0, height: 84.0),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          titleText,
                          const SizedBox(height: 4),
                          subtitleText,
                          const SizedBox(height: 10),
                          ctaButton,
                        ],
                      ),
                    ),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    buildShowcase(
                      width: double.infinity,
                      height: showcaseHeight,
                    ),
                    SizedBox(height: compactVertical ? 10 : 16),
                    titleText,
                    SizedBox(height: compactVertical ? 4 : 6),
                    subtitleText,
                    SizedBox(height: compactVertical ? 10 : 18),
                    ctaButton,
                  ],
                ),
        ),
      ),
    );
  }
}

/// 定制极细双相框重叠矢量徽章画师（呼应「与你同框」双相框重叠意象）。
class _EmptyDoubleFrameBadgePainter extends CustomPainter {
  const _EmptyDoubleFrameBadgePainter({
    required this.strokeColor,
    required this.accentColor,
  });

  final Color strokeColor;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    final double cx = size.width * 0.5;
    final double cy = size.height * 0.5;

    final Paint backFrame = Paint()
      ..color = strokeColor.withValues(alpha: 0.42)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..isAntiAlias = true;
    final Paint frontFrame = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..isAntiAlias = true;
    final Paint accentPaint = Paint()
      ..color = accentColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final Paint horizonPaint = Paint()
      ..color = accentColor.withValues(alpha: 0.65)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.05
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    // 后置微倾相框
    canvas.save();
    canvas.translate(cx + 4.2, cy - 2.6);
    canvas.rotate(0.14);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: 19.0, height: 22.0),
        const Radius.circular(3.8),
      ),
      backFrame,
    );
    canvas.restore();

    // 前置主相框
    canvas.save();
    canvas.translate(cx - 3.6, cy + 2.2);
    canvas.rotate(-0.08);
    final RRect frontRRect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset.zero, width: 20.0, height: 23.0),
      const Radius.circular(4.0),
    );
    canvas.drawRRect(frontRRect, frontFrame);
    // 框内暖金太阳微点与极简山脊线
    canvas.drawCircle(const Offset(-3.2, -3.8), 2.0, accentPaint);
    final Path ridge = Path()
      ..moveTo(-5.8, 4.6)
      ..lineTo(-1.2, 0.2)
      ..lineTo(2.0, 3.0)
      ..lineTo(4.2, 1.2)
      ..lineTo(6.0, 4.6);
    canvas.drawPath(ridge, horizonPaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _EmptyDoubleFrameBadgePainter oldDelegate) {
    return oldDelegate.strokeColor != strokeColor ||
        oldDelegate.accentColor != accentColor;
  }
}

/// V8.0-M4「1 + 2 融合 · 实体相纸微光（Silky Photo Glint）」：
/// - 严格裁切在主画报封面照片圆角内部（不扫白框与文字，抽屉小卡零扫光）；
/// - 45° 宽幅渐隐柔光：浅色 4 主题柔和纯白（峰值 11%–16%），静夜暖炭微暖柔金（峰值 10%–12%）；
/// - 三层防乱闪触发：
///   1) 仪式一次性（`highlightNew`）：900ms 慢掠 1 遍，播完立即回调 [onHighlightNewConsumed] 清零；
///   2) 拨牌落稳轻掠（`deckChangeEpoch`）：250ms 防抖，仅对最终停住封面 700ms 轻掠 1 遍；
///   3) 陀螺仪手腕轻晃微光（`enableTiltGlint`）：静止可见时 `|ΔtiltX| >= 0.28` 触发物理反光并带 2.5s 冷却锁，
///      静止握持 0 重绘，切 Tab / 滚出首屏 / 退后台自动停止监听；
/// - 尊重 [AppMotion.reduceMotionOf]。
class SilkyPhotoGlint extends StatefulWidget {
  const SilkyPhotoGlint({
    super.key,
    required this.isLight,
    required this.highlightNew,
    required this.child,
    this.darkGlintColor,
    this.onHighlightNewConsumed,
    this.deckChangeEpoch = 0,
    this.enableTiltGlint = false,
  });

  final bool isLight;
  final bool highlightNew;
  final Color? darkGlintColor;
  final VoidCallback? onHighlightNewConsumed;
  final int deckChangeEpoch;
  final bool enableTiltGlint;
  final Widget child;

  @override
  State<SilkyPhotoGlint> createState() => _SilkyPhotoGlintState();
}

class _SilkyPhotoGlintState extends State<SilkyPhotoGlint>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const double _tiltTriggerThreshold = 0.28;
  static const Duration _tiltCooldown = Duration(milliseconds: 2500);
  static const Duration _deckDebounceDuration = Duration(milliseconds: 250);

  late final AnimationController _controller;
  late final CurvedAnimation _curved;
  Timer? _deckDebounceTimer;
  double _peakAlpha = 0.0;
  bool _pendingConsumeHighlight = false;
  bool _tiltAttached = false;
  bool _appResumed = true;
  double? _tiltAnchorX;
  DateTime? _lastTiltGlintAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..addStatusListener(_onAnimStatus);
    _curved = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeInOutCubic,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.highlightNew) {
        _triggerCeremonyGlint();
      } else if (widget.deckChangeEpoch > 0) {
        _scheduleDeckSettleGlint();
      }
      _syncTiltSubscription();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTiltSubscription();
  }

  @override
  void didUpdateWidget(covariant SilkyPhotoGlint oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.highlightNew && !oldWidget.highlightNew) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.highlightNew) {
          _triggerCeremonyGlint();
        }
      });
    }
    if (widget.deckChangeEpoch != oldWidget.deckChangeEpoch &&
        widget.deckChangeEpoch > 0) {
      _scheduleDeckSettleGlint();
    }
    if (widget.enableTiltGlint != oldWidget.enableTiltGlint) {
      _syncTiltSubscription();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final nextResumed = state == AppLifecycleState.resumed;
    if (nextResumed == _appResumed) return;
    _appResumed = nextResumed;
    _syncTiltSubscription();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _deckDebounceTimer?.cancel();
    _detachTilt();
    _controller.removeStatusListener(_onAnimStatus);
    _curved.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onAnimStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      final shouldConsume = _pendingConsumeHighlight;
      _pendingConsumeHighlight = false;
      if (mounted) {
        setState(() {});
      }
      if (shouldConsume) {
        widget.onHighlightNewConsumed?.call();
      }
    }
  }

  void _triggerCeremonyGlint() {
    if (!mounted) return;
    if (AppMotion.reduceMotionOf(context)) {
      widget.onHighlightNewConsumed?.call();
      return;
    }
    _deckDebounceTimer?.cancel();
    _pendingConsumeHighlight = true;
    _runSweep(
      duration: const Duration(milliseconds: 900),
      peakAlpha: widget.isLight ? 0.16 : 0.12,
    );
  }

  void _scheduleDeckSettleGlint() {
    _deckDebounceTimer?.cancel();
    _deckDebounceTimer = Timer(_deckDebounceDuration, () {
      _deckDebounceTimer = null;
      if (!mounted || AppMotion.reduceMotionOf(context)) return;
      if (_pendingConsumeHighlight && _controller.isAnimating) return;
      _runSweep(
        duration: const Duration(milliseconds: 700),
        peakAlpha: widget.isLight ? 0.12 : 0.10,
      );
    });
  }

  void _runSweep({required Duration duration, required double peakAlpha}) {
    if (!mounted) return;
    _peakAlpha = peakAlpha;
    _controller.duration = duration;
    setState(() {});
    _controller.forward(from: 0.0);
  }

  void _syncTiltSubscription() {
    if (!mounted) {
      _detachTilt();
      return;
    }
    final bool shouldListen =
        widget.enableTiltGlint &&
        _appResumed &&
        !AppMotion.reduceMotionOf(context);
    if (shouldListen && !_tiltAttached) {
      _tiltAttached = true;
      _tiltAnchorX = TiltSensorService.instance.tilt.value.dx;
      TiltSensorService.instance.attach();
      TiltSensorService.instance.tilt.addListener(_onTiltChanged);
    } else if (!shouldListen && _tiltAttached) {
      _detachTilt();
    }
  }

  void _detachTilt() {
    if (!_tiltAttached) return;
    _tiltAttached = false;
    _tiltAnchorX = null;
    TiltSensorService.instance.tilt.removeListener(_onTiltChanged);
    TiltSensorService.instance.detach();
  }

  void _onTiltChanged() {
    if (!mounted || !_tiltAttached || !_appResumed) return;
    if (AppMotion.reduceMotionOf(context)) return;
    final double currentX = TiltSensorService.instance.tilt.value.dx;
    final double? anchor = _tiltAnchorX;
    if (anchor == null) {
      _tiltAnchorX = currentX;
      return;
    }
    final double delta = (currentX - anchor).abs();
    if (delta < _tiltTriggerThreshold) {
      return;
    }
    final now = DateTime.now();
    if (_lastTiltGlintAt != null &&
        now.difference(_lastTiltGlintAt!) < _tiltCooldown) {
      return;
    }
    if (_controller.isAnimating) {
      return;
    }
    _tiltAnchorX = currentX;
    _lastTiltGlintAt = now;
    _runSweep(
      duration: const Duration(milliseconds: 720),
      peakAlpha: widget.isLight ? 0.11 : 0.10,
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool active =
        _controller.isAnimating && !AppMotion.reduceMotionOf(context);
    if (!active) {
      return widget.child;
    }
    final Color glintColor = widget.isLight
        ? Colors.white
        : (widget.darkGlintColor ?? const Color(0xFFE6E6EC));
    final double peak = _peakAlpha;

    return Stack(
      fit: StackFit.passthrough,
      children: <Widget>[
        widget.child,
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: AnimatedBuilder(
                animation: _curved,
                builder: (context, _) {
                  final double t = _curved.value;
                  // 首尾自然淡入淡出，避免边缘突然起止
                  final double envelope = (t < 0.15
                          ? (t / 0.15)
                          : (t > 0.85 ? ((1.0 - t) / 0.15) : 1.0))
                      .clamp(0.0, 1.0);
                  final double effPeak = peak * envelope;
                  final double p = -1.65 + t * 3.3;
                  return DecoratedBox(
                    key: const Key('silky_photo_glint_overlay'),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment(p - 0.72, -1.0),
                        end: Alignment(p + 0.72, 1.0),
                        colors: <Color>[
                          Colors.transparent,
                          glintColor.withValues(alpha: effPeak * 0.42),
                          glintColor.withValues(alpha: effPeak),
                          glintColor.withValues(alpha: effPeak * 0.42),
                          Colors.transparent,
                        ],
                        stops: const <double>[0.0, 0.34, 0.50, 0.66, 1.0],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 置顶全宽精装实体相纸装裱画报卡。
class HomeFeaturedAlbumCard extends StatelessWidget {
  const HomeFeaturedAlbumCard({
    super.key,
    required this.album,
    required this.albumTheme,
    required this.screenWidth,
    required this.dpr,
    required this.tilt,
    required this.highlightNew,
    required this.onOpenAlbum,
    required this.onLongPress,
    this.onPlayAlbum,
    this.showPlayButton = true,
    this.coverAspectRatio,
    this.onHighlightNewConsumed,
    this.deckChangeEpoch = 0,
    this.enableTiltGlint = false,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme albumTheme;
  final double screenWidth;
  final double dpr;
  final Offset tilt;
  final bool highlightNew;
  final VoidCallback onOpenAlbum;
  final VoidCallback onLongPress;
  final VoidCallback? onPlayAlbum;
  final bool showPlayButton;
  final double? coverAspectRatio;
  final VoidCallback? onHighlightNewConsumed;
  final int deckChangeEpoch;
  final bool enableTiltGlint;

  @override
  Widget build(BuildContext context) {
    final cover = album.coverPhotoOrNull;

    return GestureDetector(
      onLongPress: onLongPress,
      child: SpringPressable(
        onTap: onOpenAlbum,
        borderRadius: albumTheme.cardRadius,
        pressedScale: 0.975,
        rippleColor: albumTheme.accent,
        child: FramedPhotoShell(
          theme: albumTheme,
          footer: Padding(
            padding: EdgeInsets.fromLTRB(
              14,
              11,
              (showPlayButton && onPlayAlbum != null) ? 12 : 14,
              13,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        album.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.albumTitleStyle.copyWith(
                          fontSize: 20.5,
                          height: 1.22,
                          letterSpacing: albumTheme.pack.titleLetterSpacing,
                          color: albumTheme.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${album.date} · ${album.photos.length} 帧记忆',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.monoMetaStyle(
                          fontSize: 11.5,
                          color: albumTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (showPlayButton && onPlayAlbum != null) ...<Widget>[
                  const SizedBox(width: 12),
                  JewelPlayButton(
                    size: 44,
                    tilt: tilt,
                    theme: albumTheme,
                    accentColor: albumTheme.accent,
                    semanticLabel: '放映回忆',
                    onPressed: onPlayAlbum!,
                  ),
                ],
              ],
            ),
          ),
          child: AspectRatio(
            aspectRatio: coverAspectRatio ?? 1.62,
            child: SilkyPhotoGlint(
              isLight: albumTheme.isLight,
              darkGlintColor: Color.lerp(
                albumTheme.textPrimary,
                albumTheme.accent,
                0.35,
              ),
              highlightNew: highlightNew,
              onHighlightNewConsumed: onHighlightNewConsumed,
              deckChangeEpoch: deckChangeEpoch,
              enableTiltGlint: enableTiltGlint,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  if (cover != null)
                    AlbumCoverCropImage(
                      album: album,
                      coverPhotoOverride: cover,
                      defaultAlignment: Alignment.center,
                      image: PhotoImageProviders.stillForTier(
                        cover.assetPath,
                        tier: PhotoDecodeTier.fullHero,
                        logicalScreenWidth: screenWidth,
                        devicePixelRatio: dpr,
                        isAnimated: cover.isAnimatedImage,
                        sha256: cover.sha256,
                      ),
                    )
                  else
                    HomeEmptyCoverPlaceholder(
                      album: album,
                      albumTheme: albumTheme,
                      showSubtitle: true,
                    ),
                  Positioned.fill(
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: <Color>[
                              Colors.transparent,
                              AppTheme.warmScrimDark.withValues(alpha: 0.08),
                            ],
                            stops: const <double>[0.72, 1.0],
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (album.category.trim().isNotEmpty || album.isPinned)
                    Positioned(
                      top: 10,
                      left: 10,
                      right: 10,
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(
                              albumTheme.controlPillRadius,
                            ),
                            color: albumTheme.glassFillElevated.withValues(
                              alpha: albumTheme.isLight ? 0.90 : 0.86,
                            ),
                            border: Border.all(
                              color: albumTheme.cardBorderColor,
                              width: albumTheme.cardBorderWidth,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              if (album.isPinned) ...<Widget>[
                                Icon(
                                  Icons.push_pin_rounded,
                                  size: 11,
                                  color: albumTheme.accent,
                                ),
                                if (album.category.trim().isNotEmpty)
                                  const SizedBox(width: 4)
                                else ...<Widget>[
                                  const SizedBox(width: 3),
                                  Text(
                                    '置顶',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      fontSize: 11.2,
                                      color: albumTheme.textPrimary,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ],
                              if (album.category.trim().isNotEmpty)
                                Flexible(
                                  child: Text(
                                    album.category,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      fontSize: 11.2,
                                      color: albumTheme.textPrimary,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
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

/// 空相册封面渐变占位。
class HomeEmptyCoverPlaceholder extends StatelessWidget {
  const HomeEmptyCoverPlaceholder({
    super.key,
    required this.album,
    required this.albumTheme,
    this.showSubtitle = false,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme albumTheme;
  final bool showSubtitle;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            albumTheme.surfaceSecondary,
            albumTheme.surfacePrimary,
          ],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.photo_library_outlined,
              size: showSubtitle ? 40 : 32,
              color: albumTheme.textSecondary.withValues(alpha: 0.72),
            ),
            if (showSubtitle && album.subtitle.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  album.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    color: albumTheme.textSecondary,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 全宽精装横向 CardSwap 3D 叠牌画册宽卡（所有次级相册统一保留）。
class HomeHorizontalAlbumCard extends StatefulWidget {
  const HomeHorizontalAlbumCard({
    super.key,
    required this.album,
    required this.pageTheme,
    required this.albumTheme,
    required this.screenWidth,
    required this.dpr,
    required this.highlightNew,
    required this.onOpenAlbum,
    required this.onLongPress,
    this.onPlayAlbum,
    this.showPlayButton = true,
    this.isDragPlaceholder = false,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme pageTheme;
  final AdaptivePhotoTheme albumTheme;
  final double screenWidth;
  final double dpr;
  final bool highlightNew;
  final VoidCallback onOpenAlbum;
  final VoidCallback onLongPress;
  final VoidCallback? onPlayAlbum;
  final bool showPlayButton;
  final bool isDragPlaceholder;

  @override
  State<HomeHorizontalAlbumCard> createState() =>
      _HomeHorizontalAlbumCardState();
}

class _HomeHorizontalAlbumCardState extends State<HomeHorizontalAlbumCard> {
  int _frontIndex = 0;

  @override
  void didUpdateWidget(covariant HomeHorizontalAlbumCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.album.photos.isEmpty ||
        _frontIndex >= widget.album.photos.length) {
      _frontIndex = 0;
    }
  }

  String _resolveSnippet() {
    final photos = widget.album.photos;
    if (photos.isNotEmpty) {
      final safeIdx = _frontIndex.clamp(0, photos.length - 1);
      final caption = photos[safeIdx].caption.trim();
      if (caption.isNotEmpty) return caption;
    }
    final sub = widget.album.subtitle.trim();
    if (sub.isNotEmpty) return sub;
    return '轻触翻阅此刻的光影故事';
  }

  @override
  Widget build(BuildContext context) {
    final album = widget.album;
    final pageTheme = widget.pageTheme;
    final albumTheme = widget.albumTheme;
    final photos = album.photos;
    final snippet = _resolveSnippet();
    final bool hasMultiple = photos.length >= 2;
    final String countText = hasMultiple
        ? '${_frontIndex + 1} / ${photos.length} 帧'
        : '${photos.length} 帧记忆';

    final double cardRadius = pageTheme.cardRadius;
    final double badgeRadius = pageTheme.controlPillRadius;
    final double playRadius = (pageTheme.dockRadius - 12.0).clamp(10.0, 16.0);
    final Color shadowInk = pageTheme.pack.opticalShadowInk;
    final bool hasCategory = album.category.trim().isNotEmpty;

    Widget card = OpticalRimOverlay(
      theme: pageTheme,
      borderRadius: cardRadius,
      inset: pageTheme.cardBorderWidth,
      child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: widget.onLongPress,
      child: AnimatedContainer(
        duration: pageTheme.effectiveSwitchDuration(context),
        curve: pageTheme.pack.switchCurve,
        padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(cardRadius),
          color: pageTheme.cardSurfaceBg,
          border: Border.all(
            color: pageTheme.cardBorderColor,
            width: pageTheme.cardBorderWidth,
          ),
          boxShadow: pageTheme.shadowStrength <= 0.01
              ? const <BoxShadow>[]
              : <BoxShadow>[
                  BoxShadow(
                    color: shadowInk.withValues(
                      alpha: (pageTheme.isLight ? 0.055 : 0.22) *
                          pageTheme.shadowStrength,
                    ),
                    blurRadius: 8,
                    offset: const Offset(0, 2.5),
                  ),
                  BoxShadow(
                    color: shadowInk.withValues(
                      alpha: (pageTheme.isLight ? 0.05 : 0.18) *
                          pageTheme.shadowStrength,
                    ),
                    blurRadius: 20,
                    offset: const Offset(0, 7),
                  ),
                ],
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            CardSwapStack(
              photos: photos,
              theme: pageTheme,
              screenWidth: widget.screenWidth,
              devicePixelRatio: widget.dpr,
              onSingleCardTap: widget.onOpenAlbum,
              onFrontPhotoChanged: (idx) {
                if (!mounted || idx == _frontIndex) return;
                setState(() => _frontIndex = idx);
              },
            ),
            const SizedBox(width: 14),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onOpenAlbum,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 130),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: <Widget>[
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              if (album.isPinned) ...<Widget>[
                                Icon(
                                  Icons.push_pin_rounded,
                                  size: 11.5,
                                  color: albumTheme.accent,
                                ),
                                const SizedBox(width: 4),
                              ],
                              if (hasCategory) ...<Widget>[
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 96,
                                  ),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(
                                        badgeRadius,
                                      ),
                                      color: albumTheme.accent.withValues(
                                        alpha: pageTheme.isLight ? 0.12 : 0.20,
                                      ),
                                    ),
                                    child: Text(
                                      album.category,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.metaStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w500,
                                        color: albumTheme.accent,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                              ],
                              Expanded(
                                child: Text(
                                  album.date,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.monoMetaStyle(
                                    fontSize: 11.5,
                                    color: pageTheme.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            album.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.chapterQuoteStyle.copyWith(
                              fontSize: 17,
                              height: 1.22,
                              fontWeight: FontWeight.w500,
                              color: pageTheme.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 5),
                          AnimatedSwitcher(
                            duration: AppMotion.reduceMotionOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 240),
                            layoutBuilder: (currentChild, previousChildren) =>
                                Stack(
                              alignment: Alignment.centerLeft,
                              children: <Widget>[
                                ...previousChildren,
                                ?currentChild,
                              ],
                            ),
                            child: Text(
                              snippet,
                              key: ValueKey<String>(
                                '${album.albumId}_${_frontIndex}_$snippet',
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 12.5,
                                height: 1.38,
                                color: pageTheme.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Flexible(
                                  child: Text(
                                    countText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.monoMetaStyle(
                                      fontSize: 11.5,
                                      color: pageTheme.textSecondary,
                                    ),
                                  ),
                                ),
                                if (hasMultiple) ...<Widget>[
                                  const SizedBox(width: 5),
                                  Icon(
                                    Icons.layers_outlined,
                                    size: 12,
                                    color: pageTheme.textSecondary.withValues(
                                      alpha: 0.78,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (widget.showPlayButton &&
                              widget.onPlayAlbum != null) ...<Widget>[
                            const SizedBox(width: 6),
                            Semantics(
                              button: true,
                              label: '放映「${album.title}」',
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: widget.onPlayAlbum,
                                child: SizedBox(
                                  width: 40,
                                  height: 40,
                                  child: Center(
                                    child: Container(
                                      width: 32,
                                      height: 32,
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(
                                          playRadius,
                                        ),
                                        color: pageTheme.controlActiveBg,
                                      ),
                                      child: Icon(
                                        Icons.play_arrow_rounded,
                                        size: 18,
                                        color: pageTheme.controlActiveFg,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      ),
    );

    // V8.0-M4：抽屉小卡与次级卡片不再做切页弹跳与扫光，保持实体相纸克制纯色质感
    if (widget.isDragPlaceholder) {
      return Opacity(opacity: 0.24, child: card);
    }
    return card;
  }
}

/// 1~2 本相册时的克制补白新建入口卡片。
class HomeCreateAlbumInlineTile extends StatelessWidget {
  const HomeCreateAlbumInlineTile({
    super.key,
    required this.theme,
    required this.coupleSignature,
    required this.onTap,
  });

  final AdaptivePhotoTheme theme;
  final String coupleSignature;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final double tileRadius = theme.cardRadius;
    final double iconRadius = (theme.dockRadius - 10.0).clamp(12.0, 17.0);
    return SpringPressable(
      onTap: onTap,
      borderRadius: tileRadius,
      rippleColor: theme.accent,
      child: AnimatedContainer(
        duration: theme.effectiveSwitchDuration(context),
        curve: theme.pack.switchCurve,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(tileRadius),
          color: theme.cardSurfaceBg.withValues(alpha: 0.72),
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: Row(
          children: <Widget>[
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(iconRadius),
                color: theme.controlActiveBg.withValues(
                  alpha: theme.isLight ? 0.08 : 0.14,
                ),
              ),
              child: Icon(
                Icons.add_rounded,
                size: 18,
                color: theme.textPrimary,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '收录下一本专属影集',
                    style: AppTheme.bodyStyle.copyWith(
                      fontSize: 14,
                      color: theme.textPrimary,
                    ),
                  ),
                  Text(
                    coupleSignature,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.secondaryMetaStyle.copyWith(
                      fontSize: 11.5,
                      color: theme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: 19,
              color: theme.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}
