import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../theme/theme_typography.dart';
import '../clock_album_models.dart';
import '../system_second_clock_controller.dart';

/// 表盘 4：镂空微光点阵电子相框钟（主 `5×7` 镂空点阵 `HH:MM` + 等宽 60 格微光秒轨）。
///
/// 120Hz 渲染与功耗架构：
/// - **全盘零 `BackdropFilter`**（底部胶囊改用高定半透深玻璃渐变+1px 描边），成就 5 款最低 GPU 功耗；
/// - 主 `5×7` 点阵与 60 格秒轨分离为 2 个独立 [RepaintBoundary] + 2 个 [CustomPainter]；
/// - `_DotMatrixDigitsPainter` 通过 `super(repaint: waveListenable)` 直驱重绘并缓存复用 `Paint`，
///   整分 880ms 波浪动画期间 **0 次 Widget rebuild**；
/// - 每个亮圆点与秒轨点底层均先绘紧凑深色暗托晕（`rgba(12,10,9,0.42)`, `r * 1.45`）且右端 `SSs` 补深影，
///   确保纯白雪景照片下依然清晰锐利；
/// - 整盘提供动态当前时间 [Semantics] 标签，无障碍读屏清晰报时。
class DotMatrixClockFace extends StatelessWidget {
  const DotMatrixClockFace({
    super.key,
    required this.controller,
    required this.displayContext,
  });

  final SystemSecondClockController controller;
  final ClockPhotoDisplayContext displayContext;

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final double contentOpacity = displayContext.clockContentOpacity;
    final ClockThemePalette palette = displayContext.effectivePalette;
    final Color primaryInk = palette.textPrimary;
    final Color secondaryInk = palette.textSecondary;
    final Color accentInk = palette.accentInk;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double availW = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : screenSize.width;
          final double availH = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : screenSize.height;

          // 基准总宽约 656dp（对称居中：主阵 532 + 左右均衡读数余量 2×54），总高约 296dp。
          const double baseWidth = 656.0;
          const double baseHeight = 296.0;
          final double fitW = ((availW - 32.0).clamp(240.0, 2400.0)) / baseWidth;
          final double fitH = ((availH - 24.0).clamp(170.0, 1600.0)) / baseHeight;
          final double visualTarget = math.min(
            availW / 1020.0,
            availH / 680.0,
          );
          final double scale = math
              .min(math.min(fitW, fitH), visualTarget.clamp(0.54, 1.12))
              .clamp(0.45, 1.12);

          final double matrixWidth = 532.0 * scale;
          final double matrixHeight = 148.0 * scale;
          final double secLabelWidth = 42.0 * scale;
          final double secLabelGap = 12.0 * scale;
          final double railHeight = 18.0 * scale;

          final List<Shadow> metaShadows = <Shadow>[
            Shadow(
              offset: Offset(0, 1.0 * scale),
              blurRadius: 3.5 * scale,
              color: Color.fromRGBO(0, 0, 0, 0.66 * contentOpacity),
            ),
            Shadow(
              offset: Offset(0, 1.5 * scale),
              blurRadius: 8.0 * scale,
              color: Color.fromRGBO(0, 0, 0, 0.44 * contentOpacity),
            ),
          ];

          final _DotFooterInfo? footer = _resolveFooter(displayContext);

          return Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 16.0 * scale,
              vertical: 8.0 * scale,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                // 顶部轻量日期：YYYY.MM.DD · MON · 农历XX
                RepaintBoundary(
                  child: ValueListenableBuilder<ClockDateSnapshot>(
                    valueListenable: controller.dateSnapshotNotifier,
                    builder: (BuildContext context, ClockDateSnapshot snap, _) {
                      final String text = snap.lunarText.isNotEmpty
                          ? '${snap.dateKey}  ·  ${snap.weekdayEnShort}  ·  ${snap.lunarText}'
                          : '${snap.dateKey}  ·  ${snap.weekdayEnShort}';
                      return Text(
                        displayContext.withAnniversary(text),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: ThemeTypography.numeralStyle(
                          color: secondaryInk.withValues(
                            alpha: 0.92 * contentOpacity,
                          ),
                          fontSize: (14.5 * scale).clamp(10.0, 17.0),
                          fontWeight: FontWeight.w400,
                          letterSpacing: 1.5 * scale,
                          height: 1.25,
                        ).copyWith(shadows: metaShadows),
                      );
                    },
                  ),
                ),
                SizedBox(height: 18.0 * scale),
                // RepaintBoundary #1：主 5×7 镂空圆点矩阵 HH:MM（单监听原子 hourMinuteNotifier，
                // 携带动态当前时间语义标签，每秒 0 rebuild）
                RepaintBoundary(
                  child: _DotMatrixMainClock(
                    hourMinuteNotifier: controller.hourMinuteNotifier,
                    width: matrixWidth,
                    height: matrixHeight,
                    contentOpacity: contentOpacity,
                    reduceMotion: displayContext.reduceMotion,
                    palette: palette,
                  ),
                ),
                // RepaintBoundary #2：等宽 60 格微光秒轨 + 右端带深影 SSs 读数（关闭秒数时平滑隐藏；
                // reduceMotion 下不挂载 AnimatedSize，彻底避免 Duration.zero 布局重入崩溃）
                _buildOptionalAnimatedSize(
                  reduceMotion: displayContext.reduceMotion,
                  duration: const Duration(milliseconds: 220),
                  child: displayContext.showSeconds
                      ? Padding(
                          padding: EdgeInsets.only(top: 18.0 * scale),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: RepaintBoundary(
                              key: const Key('clock_seconds_display'),
                              child: ValueListenableBuilder<int>(
                                valueListenable: controller.secondNotifier,
                                builder: (BuildContext context, int sec, _) {
                                  final int clampedSec = sec.clamp(0, 59);
                                  // 左侧等宽透明占位，使 60 格秒轨与上方 HH:MM 点阵中心线 100% 垂直重合
                                  return Semantics(
                                    label: '$clampedSec 秒',
                                    excludeSemantics: true,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: <Widget>[
                                        SizedBox(
                                          width: secLabelWidth + secLabelGap,
                                        ),
                                        SizedBox(
                                          width: matrixWidth,
                                          height: railHeight,
                                          child: CustomPaint(
                                            painter:
                                                _DotMatrixSecondRailPainter(
                                                  second: clampedSec,
                                                  contentOpacity:
                                                      contentOpacity,
                                                  palette: palette,
                                                ),
                                          ),
                                        ),
                                        SizedBox(width: secLabelGap),
                                        SizedBox(
                                          width: secLabelWidth,
                                          child: FittedBox(
                                            fit: BoxFit.scaleDown,
                                            alignment: Alignment.centerLeft,
                                            child: Text(
                                              '${clampedSec.toString().padLeft(2, '0')}s',
                                              maxLines: 1,
                                              softWrap: false,
                                              style:
                                                  ThemeTypography.numeralStyle(
                                                    color: accentInk.withValues(
                                                      alpha:
                                                          0.96 * contentOpacity,
                                                    ),
                                                    fontSize: (14.5 * scale)
                                                        .clamp(10.0, 17.0),
                                                    fontWeight: FontWeight.w500,
                                                    letterSpacing: 0.4 * scale,
                                                    height: 1.1,
                                                  ).copyWith(
                                                    shadows: metaShadows,
                                                  ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                // 下方零模糊深玻璃小胶囊（全盘 0 BackdropFilter 成就最低 GPU 功耗）
                if (footer != null) ...<Widget>[
                  SizedBox(height: 16.0 * scale),
                  RepaintBoundary(
                    child: Container(
                      constraints: BoxConstraints(maxWidth: matrixWidth),
                      padding: EdgeInsets.symmetric(
                        horizontal: (18.0 * scale).clamp(11.0, 22.0),
                        vertical: (7.0 * scale).clamp(5.0, 10.0),
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999.0),
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[
                            palette.glassFillTop.withValues(alpha: 0.66),
                            palette.glassFillBottom.withValues(alpha: 0.72),
                          ],
                        ),
                        border: Border.all(
                          color: palette.glassBorder.withValues(
                            alpha: 0.26 * contentOpacity,
                          ),
                          width: 0.9,
                        ),
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: const Color(0xFF000000).withValues(
                              alpha: 0.24,
                            ),
                            blurRadius: 10.0 * scale,
                            offset: Offset(0, 3.0 * scale),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (footer.showHeart) ...<Widget>[
                            Icon(
                              Icons.favorite_rounded,
                              size: (12.5 * scale).clamp(9.5, 15.0),
                              color: primaryInk.withValues(
                                alpha: 0.90 * contentOpacity,
                              ),
                            ),
                            SizedBox(width: 6.0 * scale),
                          ],
                          Flexible(
                            child: Text(
                              footer.text,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.editorialCaptionStyle(
                                color: primaryInk.withValues(
                                  alpha: 0.92 * contentOpacity,
                                ),
                                fontSize: (13.0 * scale).clamp(9.5, 15.0),
                                fontWeight: FontWeight.w400,
                                letterSpacing: 0.4 * scale,
                                height: 1.2,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }

  static Widget _buildOptionalAnimatedSize({
    required bool reduceMotion,
    required Duration duration,
    required Widget child,
  }) {
    if (reduceMotion) return child;
    return AnimatedSize(
      duration: duration,
      curve: Curves.easeOutCubic,
      child: child,
    );
  }

  static _DotFooterInfo? _resolveFooter(ClockPhotoDisplayContext ctx) {
    final int? days = ctx.togetherDays;
    final String? daysLabel = (days != null && days > 0)
        ? (ctx.isCouplePaired ? '相伴 $days 天' : '记录 $days 天')
        : null;
    final String caption = ctx.effectiveLocationCaption;
    final String? anniversary = ctx.anniversaryCountdownLabel;

    if (daysLabel != null) {
      final String tail = caption.isNotEmpty
          ? ' · $caption'
          : (anniversary != null ? ' · $anniversary' : '');
      return _DotFooterInfo(
        showHeart: ctx.isCouplePaired,
        text: '$daysLabel$tail',
      );
    }
    if (anniversary != null) {
      final String tail = caption.isNotEmpty ? ' · $caption' : '';
      return _DotFooterInfo(showHeart: false, text: '$anniversary$tail');
    }
    if (caption.isNotEmpty) {
      return _DotFooterInfo(showHeart: false, text: caption);
    }
    return null;
  }
}

class _DotFooterInfo {
  const _DotFooterInfo({required this.showHeart, required this.text});

  final bool showHeart;
  final String text;
}

/// 主 `5×7` 镂空圆点矩阵组件：单监听原子 `hourMinuteNotifier`（`hour * 60 + minute`），
/// 通过 `super(repaint: _waveController)` 驱动 `CustomPainter`，波浪动画期 0 次 Widget rebuild，
/// 并对外暴露动态当前时间无障碍语义标签。
class _DotMatrixMainClock extends StatefulWidget {
  const _DotMatrixMainClock({
    required this.hourMinuteNotifier,
    required this.width,
    required this.height,
    required this.contentOpacity,
    required this.reduceMotion,
    required this.palette,
  });

  final ValueNotifier<int> hourMinuteNotifier;
  final double width;
  final double height;
  final double contentOpacity;
  final bool reduceMotion;
  final ClockThemePalette palette;

  @override
  State<_DotMatrixMainClock> createState() => _DotMatrixMainClockState();
}

class _DotMatrixMainClockState extends State<_DotMatrixMainClock>
    with SingleTickerProviderStateMixin {
  static const int _totalLogicalCols = 21; // 5 + 5 + 1(colon) + 5 + 5
  static const double _colStaggerMs = 35.0;
  static const double _cellFadeMs = 180.0;
  static const int _totalWaveMs =
      (_totalLogicalCols - 1) * 35 + 180; // 880ms 有限单次波浪

  late final AnimationController _waveController;
  late List<bool> _previousGrid;
  late List<bool> _currentGrid;
  late int _lastHourMinute;
  late _DotMatrixDigitsPainter _painter;

  @override
  void initState() {
    super.initState();
    _lastHourMinute = widget.hourMinuteNotifier.value;
    _currentGrid = _buildGridFromTotalMinutes(_lastHourMinute);
    _previousGrid = List<bool>.of(_currentGrid);
    _waveController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: _totalWaveMs),
      value: 1.0,
    );
    _painter = _createPainter();
    widget.hourMinuteNotifier.addListener(_onTimeChanged);
  }

  _DotMatrixDigitsPainter _createPainter() {
    return _DotMatrixDigitsPainter(
      previousGrid: _previousGrid,
      currentGrid: _currentGrid,
      waveListenable: _waveController,
      totalWaveMs: _totalWaveMs.toDouble(),
      colStaggerMs: _colStaggerMs,
      cellFadeMs: _cellFadeMs,
      contentOpacity: widget.contentOpacity,
      palette: widget.palette,
    );
  }

  @override
  void didUpdateWidget(covariant _DotMatrixMainClock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.hourMinuteNotifier != widget.hourMinuteNotifier) {
      oldWidget.hourMinuteNotifier.removeListener(_onTimeChanged);
      widget.hourMinuteNotifier.addListener(_onTimeChanged);
    }
    final bool visualChanged =
        oldWidget.contentOpacity != widget.contentOpacity ||
        oldWidget.palette != widget.palette;
    final int nextHourMinute = widget.hourMinuteNotifier.value;
    if (nextHourMinute != _lastHourMinute) {
      _applyTimeChange(nextHourMinute, triggerSetState: false);
    } else if (widget.reduceMotion && _waveController.isAnimating) {
      _waveController.stop();
      _waveController.value = 1.0;
      _previousGrid = List<bool>.of(_currentGrid);
      _painter = _createPainter();
    } else if (visualChanged) {
      _painter = _createPainter();
    }
  }

  void _onTimeChanged() {
    final int nextHourMinute = widget.hourMinuteNotifier.value;
    if (nextHourMinute == _lastHourMinute) return;
    _applyTimeChange(nextHourMinute, triggerSetState: true);
  }

  void _applyTimeChange(int nextHourMinute, {required bool triggerSetState}) {
    _lastHourMinute = nextHourMinute;
    final List<bool> nextGrid = _buildGridFromTotalMinutes(nextHourMinute);
    if (widget.reduceMotion) {
      _waveController.stop();
      _waveController.value = 1.0;
      void updateStatic() {
        _previousGrid = List<bool>.of(nextGrid);
        _currentGrid = nextGrid;
        _painter = _createPainter();
      }

      if (triggerSetState) {
        setState(updateStatic);
      } else {
        updateStatic();
      }
      return;
    }

    void updateAnimated() {
      _previousGrid = _currentGrid;
      _currentGrid = nextGrid;
      _painter = _createPainter();
    }

    if (triggerSetState) {
      setState(updateAnimated);
    } else {
      updateAnimated();
    }
    _waveController.forward(from: 0.0);
  }

  @override
  void dispose() {
    widget.hourMinuteNotifier.removeListener(_onTimeChanged);
    _waveController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final int normalized = _lastHourMinute.clamp(0, 1439);
    final String hh = (normalized ~/ 60).toString().padLeft(2, '0');
    final String mm = (normalized % 60).toString().padLeft(2, '0');

    return Semantics(
      label: '当前时间 $hh:$mm',
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: CustomPaint(painter: _painter),
      ),
    );
  }

  static List<bool> _buildGridFromTotalMinutes(int totalMinutes) {
    final int normalized = totalMinutes.clamp(0, 1439);
    return _buildGrid(normalized ~/ 60, normalized % 60);
  }

  /// 构建 `21 cols × 7 rows` 布尔矩阵（行主序：`row * 21 + col`）。
  static List<bool> _buildGrid(int hour, int minute) {
    final int h0 = (hour ~/ 10).clamp(0, 9);
    final int h1 = (hour % 10).clamp(0, 9);
    final int m0 = (minute ~/ 10).clamp(0, 9);
    final int m1 = (minute % 10).clamp(0, 9);

    final List<bool> grid = List<bool>.filled(_totalLogicalCols * 7, false);

    void writeDigit(int digit, int colOffset) {
      final List<int> rows = _digitBitmaps[digit];
      for (int r = 0; r < 7; r++) {
        final int mask = rows[r];
        for (int c = 0; c < 5; c++) {
          final bool on = ((mask >> (4 - c)) & 1) == 1;
          grid[r * _totalLogicalCols + colOffset + c] = on;
        }
      }
    }

    writeDigit(h0, 0);
    writeDigit(h1, 5);
    // 冒号位于 col 10，点亮第 2 行与第 4 行
    grid[2 * _totalLogicalCols + 10] = true;
    grid[4 * _totalLogicalCols + 10] = true;
    writeDigit(m0, 11);
    writeDigit(m1, 16);
    return grid;
  }

  /// 精准端正的 `5×7` 圆点字库（每行 5 bit，bit4 为最左列）。
  static const List<List<int>> _digitBitmaps = <List<int>>[
    // 0
    <int>[0x0E, 0x11, 0x11, 0x11, 0x11, 0x11, 0x0E],
    // 1
    <int>[0x04, 0x0C, 0x04, 0x04, 0x04, 0x04, 0x0E],
    // 2
    <int>[0x0E, 0x11, 0x01, 0x06, 0x08, 0x10, 0x1F],
    // 3
    <int>[0x0E, 0x11, 0x01, 0x06, 0x01, 0x11, 0x0E],
    // 4
    <int>[0x02, 0x06, 0x0A, 0x12, 0x1F, 0x02, 0x02],
    // 5
    <int>[0x1F, 0x10, 0x1E, 0x01, 0x01, 0x11, 0x0E],
    // 6（中横落于 Row 3，与 8 / 9 视觉齐平）
    <int>[0x0E, 0x10, 0x10, 0x1E, 0x11, 0x11, 0x0E],
    // 7
    <int>[0x1F, 0x01, 0x02, 0x04, 0x08, 0x08, 0x08],
    // 8
    <int>[0x0E, 0x11, 0x11, 0x0E, 0x11, 0x11, 0x0E],
    // 9
    <int>[0x0E, 0x11, 0x11, 0x0F, 0x01, 0x11, 0x0E],
  ];
}

/// 主点阵 `CustomPainter`：
/// - `super(repaint: waveListenable)` 直驱重绘，消除动画期每帧 Widget rebuild；
/// - 缓存复用 `Paint` 实例并在每个亮圆点底层绘紧凑暗托晕（`rgba(12,10,9,0.42)`, `r * 1.45`），
///   保证亮白照片上清晰可辨且 120Hz 零卡顿。
class _DotMatrixDigitsPainter extends CustomPainter {
  _DotMatrixDigitsPainter({
    required this.previousGrid,
    required this.currentGrid,
    required this.waveListenable,
    required this.totalWaveMs,
    required this.colStaggerMs,
    required this.cellFadeMs,
    required this.contentOpacity,
    required this.palette,
  }) : _coreTint = palette.textPrimary,
       _glowTint =
           Color.lerp(palette.textPrimary, palette.accentInk, 0.45) ??
           palette.accentInk,
       _scrimTint = const Color(0xFF0C0A09),
       super(repaint: waveListenable) {
    _dimBackingPaint.color = _scrimTint.withValues(
      alpha: 0.24 * contentOpacity,
    );
    _dimPaint.color = _coreTint.withValues(alpha: 0.22 * contentOpacity);

    _staticLitBackingPaint.color = _scrimTint.withValues(
      alpha: 0.42 * contentOpacity,
    );
    _staticFarGlowPaint.color = _glowTint.withValues(
      alpha: 0.09 * contentOpacity,
    );
    _staticMidGlowPaint.color = _glowTint.withValues(
      alpha: 0.17 * contentOpacity,
    );
    _staticNearGlowPaint.color = _coreTint.withValues(
      alpha: 0.30 * contentOpacity,
    );
    _staticCorePaint.color = _coreTint.withValues(alpha: 0.98 * contentOpacity);
  }

  final List<bool> previousGrid;
  final List<bool> currentGrid;
  final ValueListenable<double> waveListenable;
  final double totalWaveMs;
  final double colStaggerMs;
  final double cellFadeMs;
  final double contentOpacity;
  final ClockThemePalette palette;

  final Color _coreTint;
  final Color _glowTint;
  final Color _scrimTint;

  // 缓存复用的固定与过渡 Paint（零每帧 Paint 分配）
  final Paint _dimBackingPaint = Paint()..style = PaintingStyle.fill;
  final Paint _dimPaint = Paint()..style = PaintingStyle.fill;
  final Paint _staticLitBackingPaint = Paint()..style = PaintingStyle.fill;
  final Paint _staticFarGlowPaint = Paint()..style = PaintingStyle.fill;
  final Paint _staticMidGlowPaint = Paint()..style = PaintingStyle.fill;
  final Paint _staticNearGlowPaint = Paint()..style = PaintingStyle.fill;
  final Paint _staticCorePaint = Paint()..style = PaintingStyle.fill;

  final Paint _animBackingPaint = Paint()..style = PaintingStyle.fill;
  final Paint _animFarGlowPaint = Paint()..style = PaintingStyle.fill;
  final Paint _animMidGlowPaint = Paint()..style = PaintingStyle.fill;
  final Paint _animNearGlowPaint = Paint()..style = PaintingStyle.fill;
  final Paint _animCorePaint = Paint()..style = PaintingStyle.fill;

  static const int _cols = 21;
  static const int _rows = 7;

  // 各逻辑列水平位置（单位：step），在数字与冒号之间插入自然视觉字距
  static const List<double> _colUnits = <double>[
    // H0 (0..4)
    0.0, 1.0, 2.0, 3.0, 4.0,
    // H1 (5..9), 间距 1.05
    6.05, 7.05, 8.05, 9.05, 10.05,
    // 冒号 (10), 左右对称间距 1.35
    12.40,
    // M0 (11..15)
    14.75, 15.75, 16.75, 17.75, 18.75,
    // M1 (16..20), 间距 1.05
    20.80, 21.80, 22.80, 23.80, 24.80,
  ];

  static const double _maxUnitX = 24.80;

  @override
  void paint(Canvas canvas, Size size) {
    final double stepX = size.width / (_maxUnitX + 1.4);
    final double stepY = size.height / _rows;
    final double step = math.min(stepX, stepY);

    final double totalGridW = _maxUnitX * step;
    final double totalGridH = (_rows - 1) * step;
    final double originX = (size.width - totalGridW) / 2.0;
    final double originY = (size.height - totalGridH) / 2.0;

    final double dimRadius = step * 0.21;
    final double litRadius = step * 0.345;
    final double waveProgress = waveListenable.value.clamp(0.0, 1.0);
    final bool isStaticFrame = waveProgress >= 0.999;
    final double elapsedMs = waveProgress * totalWaveMs;

    for (int col = 0; col < _cols; col++) {
      final double localT;
      if (isStaticFrame) {
        localT = 1.0;
      } else {
        final double localRaw = ((elapsedMs - col * colStaggerMs) / cellFadeMs)
            .clamp(0.0, 1.0);
        localT = Curves.easeOutCubic.transform(localRaw);
      }
      final double cx = originX + _colUnits[col] * step;

      for (int row = 0; row < _rows; row++) {
        // 冒号列仅渲染第 2 行与第 4 行两个冒号点，其余行保持纯净镂空
        if (col == 10 && row != 2 && row != 4) continue;

        final int idx = row * _cols + col;
        final double prevVal = previousGrid[idx] ? 1.0 : 0.0;
        final double currVal = currentGrid[idx] ? 1.0 : 0.0;
        final double intensity = (isStaticFrame || prevVal == currVal)
            ? currVal
            : prevVal + (currVal - prevVal) * localT;
        final double cy = originY + row * step;
        final Offset center = Offset(cx, cy);

        if (intensity <= 0.01) {
          canvas.drawCircle(center, dimRadius * 1.38, _dimBackingPaint);
          canvas.drawCircle(center, dimRadius, _dimPaint);
          continue;
        }

        if (intensity >= 0.995) {
          // 静态全亮点：使用预配置固定 Paint 批量绘制，零 Color 临时分配
          canvas.drawCircle(center, litRadius * 1.45, _staticLitBackingPaint);
          canvas.drawCircle(center, litRadius * 2.25, _staticFarGlowPaint);
          canvas.drawCircle(center, litRadius * 1.70, _staticMidGlowPaint);
          canvas.drawCircle(center, litRadius * 1.32, _staticNearGlowPaint);
          canvas.drawCircle(center, litRadius, _staticCorePaint);
          continue;
        }

        final double r = dimRadius + (litRadius - dimRadius) * intensity;

        // 紧凑深色暗托晕（rgba(12,10,9,0.42), r*1.45），白底照下保对比度
        _animBackingPaint.color = _scrimTint.withValues(
          alpha: 0.42 * intensity * contentOpacity,
        );
        canvas.drawCircle(center, r * 1.45, _animBackingPaint);

        // 三层渐隐柔和同心光晕（替代重高斯模糊，120Hz 零卡顿）
        _animFarGlowPaint.color = _glowTint.withValues(
          alpha: 0.09 * intensity * contentOpacity,
        );
        canvas.drawCircle(center, r * 2.25, _animFarGlowPaint);

        _animMidGlowPaint.color = _glowTint.withValues(
          alpha: 0.17 * intensity * contentOpacity,
        );
        canvas.drawCircle(center, r * 1.70, _animMidGlowPaint);

        _animNearGlowPaint.color = _coreTint.withValues(
          alpha: 0.30 * intensity * contentOpacity,
        );
        canvas.drawCircle(center, r * 1.32, _animNearGlowPaint);

        _animCorePaint.color = _coreTint.withValues(
          alpha: (0.14 + 0.84 * intensity) * contentOpacity,
        );
        canvas.drawCircle(center, r, _animCorePaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DotMatrixDigitsPainter oldDelegate) {
    return oldDelegate.contentOpacity != contentOpacity ||
        oldDelegate.palette != palette ||
        oldDelegate.currentGrid != currentGrid ||
        oldDelegate.previousGrid != previousGrid ||
        oldDelegate.waveListenable != waveListenable;
  }
}

/// 60 格微光点阵秒轨 `CustomPainter`：每秒仅独立重绘这一行，每个亮圆点均带紧凑暗托晕。
class _DotMatrixSecondRailPainter extends CustomPainter {
  _DotMatrixSecondRailPainter({
    required this.second,
    required this.contentOpacity,
    required this.palette,
  }) {
    const Color scrimInk = Color(0xFF0C0A09);
    _dimBackingPaint.color = scrimInk.withValues(alpha: 0.26 * contentOpacity);
    _dimPaint.color = palette.textPrimary.withValues(
      alpha: 0.22 * contentOpacity,
    );
    _litBackingPaint.color = scrimInk.withValues(alpha: 0.42 * contentOpacity);
    _passedGlowPaint.color = palette.accentInk.withValues(
      alpha: 0.24 * contentOpacity,
    );
    _passedCorePaint.color = palette.accentInk.withValues(
      alpha: 0.94 * contentOpacity,
    );
    _leadOuterGlowPaint.color = palette.accentInk.withValues(
      alpha: 0.26 * contentOpacity,
    );
    _leadInnerGlowPaint.color = palette.textPrimary.withValues(
      alpha: 0.44 * contentOpacity,
    );
    _leadCorePaint.color = palette.textPrimary.withValues(
      alpha: 0.98 * contentOpacity,
    );
  }

  final int second;
  final double contentOpacity;
  final ClockThemePalette palette;

  final Paint _dimBackingPaint = Paint()..style = PaintingStyle.fill;
  final Paint _dimPaint = Paint()..style = PaintingStyle.fill;
  final Paint _litBackingPaint = Paint()..style = PaintingStyle.fill;
  final Paint _passedGlowPaint = Paint()..style = PaintingStyle.fill;
  final Paint _passedCorePaint = Paint()..style = PaintingStyle.fill;
  final Paint _leadOuterGlowPaint = Paint()..style = PaintingStyle.fill;
  final Paint _leadInnerGlowPaint = Paint()..style = PaintingStyle.fill;
  final Paint _leadCorePaint = Paint()..style = PaintingStyle.fill;

  static const int _dotCount = 60;

  @override
  void paint(Canvas canvas, Size size) {
    final double cy = size.height / 2.0;
    // 与主点阵最左/最右圆点中心对齐（step * 0.7 ≈ size.width * 0.7 / 26.2）
    final double horizontalInset = (size.width * (0.7 / 26.2)).clamp(4.0, 18.0);
    final double usableWidth = math.max(1.0, size.width - horizontalInset * 2);
    final double spacing = usableWidth / (_dotCount - 1);

    final double dimRadius = (spacing * 0.21).clamp(1.2, 2.3);
    final double passedRadius = (spacing * 0.26).clamp(1.5, 2.8);
    final double leadRadius = (spacing * 0.42).clamp(2.4, 4.4);

    for (int i = 0; i < _dotCount; i++) {
      final Offset center = Offset(horizontalInset + i * spacing, cy);
      if (i < second) {
        // 已走秒点（0..second-1）：先绘紧凑暗托晕再点亮主题强调色
        canvas.drawCircle(center, passedRadius * 1.45, _litBackingPaint);
        canvas.drawCircle(center, passedRadius * 1.65, _passedGlowPaint);
        canvas.drawCircle(center, passedRadius, _passedCorePaint);
      } else if (i == second) {
        // 当前领跑秒点：紧凑暗托晕 + 略大亮白发光
        canvas.drawCircle(center, leadRadius * 1.45, _litBackingPaint);
        canvas.drawCircle(center, leadRadius * 2.1, _leadOuterGlowPaint);
        canvas.drawCircle(center, leadRadius * 1.45, _leadInnerGlowPaint);
        canvas.drawCircle(center, leadRadius, _leadCorePaint);
      } else {
        // 未到达秒点：轻暗底托 + 微光暗点
        canvas.drawCircle(center, dimRadius * 1.40, _dimBackingPaint);
        canvas.drawCircle(center, dimRadius, _dimPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DotMatrixSecondRailPainter oldDelegate) {
    return oldDelegate.second != second ||
        oldDelegate.contentOpacity != contentOpacity ||
        oldDelegate.palette != palette;
  }
}
