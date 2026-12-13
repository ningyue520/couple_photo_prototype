import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/gallery_theme_pack.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../../widgets/optical_surface_card.dart';
import '../../widgets/spring_pressable.dart';

/// V12.0 U-07：统一同框对比舞台模式（「双图并排微距联动」vs「时光卷帘叠影」）。
enum PhotoCompareStageMode { sideBySide, timeCurtain }

/// 顶部分段胶囊切换器：在同一个对比舞台内 1 步切换对比方式，无需退出重选。
class PhotoCompareModeSwitcher extends StatelessWidget {
  const PhotoCompareModeSwitcher({
    super.key,
    required this.mode,
    required this.theme,
    required this.onChanged,
  });

  final PhotoCompareStageMode mode;
  final AdaptivePhotoTheme theme;
  final ValueChanged<PhotoCompareStageMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final bool isSideBySide = mode == PhotoCompareStageMode.sideBySide;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Container(
        key: const Key('compare_mode_switcher'),
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: theme.surfaceSecondary,
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _ModeSegmentPill(
              pillKey: const Key('compare_mode_side_by_side_btn'),
              icon: Icons.view_column_rounded,
              label: '并排微距',
              selected: isSideBySide,
              theme: theme,
              onTap: () {
                if (!isSideBySide) {
                  V3HapticsBridge.trigger('light_tap');
                  onChanged(PhotoCompareStageMode.sideBySide);
                }
              },
            ),
            const SizedBox(width: 4),
            _ModeSegmentPill(
              pillKey: const Key('compare_mode_curtain_btn'),
              icon: Icons.compare_rounded,
              label: '时光卷帘',
              selected: !isSideBySide,
              theme: theme,
              onTap: () {
                if (isSideBySide) {
                  V3HapticsBridge.trigger('light_tap');
                  onChanged(PhotoCompareStageMode.timeCurtain);
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _ModeSegmentPill extends StatelessWidget {
  const _ModeSegmentPill({
    required this.pillKey,
    required this.icon,
    required this.label,
    required this.selected,
    required this.theme,
    required this.onTap,
  });

  final Key pillKey;
  final IconData icon;
  final String label;
  final bool selected;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      excludeSemantics: true,
      label: label,
      child: SpringPressable(
        key: pillKey,
        onTap: onTap,
        borderRadius: 999,
        pressedScale: 0.97,
        rippleColor: theme.accent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 36),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: selected ? theme.controlActiveBg : Colors.transparent,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  icon,
                  size: 14.5,
                  color: selected ? theme.controlActiveFg : theme.textSecondary,
                ),
                const SizedBox(width: 5),
                Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: selected ? theme.controlActiveFg : theme.textPrimary,
                    fontSize: 12.0,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 同台可切换的「时光卷帘叠影」画布，供双图对比页直接原地预览卷帘叠影效果。
class InlineTimeCurtainCanvas extends StatefulWidget {
  const InlineTimeCurtainCanvas({
    super.key,
    required this.theme,
    required this.photoA,
    required this.photoB,
    this.leftFallbackLabel = '图 A',
    this.rightFallbackLabel = '图 B',
  });

  final AdaptivePhotoTheme theme;
  final PhotoItem photoA;
  final PhotoItem photoB;
  final String leftFallbackLabel;
  final String rightFallbackLabel;

  @override
  State<InlineTimeCurtainCanvas> createState() =>
      _InlineTimeCurtainCanvasState();
}

class _InlineTimeCurtainCanvasState extends State<InlineTimeCurtainCanvas> {
  final ValueNotifier<double> _splitRatioNotifier = ValueNotifier<double>(0.5);
  bool _wasSnappedCenter = true;
  bool _swapped = false;

  @override
  void dispose() {
    _splitRatioNotifier.dispose();
    super.dispose();
  }

  void _updateSplit(double nextRaw) {
    final double clamped = nextRaw.clamp(0.06, 0.94);
    const double snapTolerance = 0.018;
    final bool nearCenter = (clamped - 0.5).abs() <= snapTolerance;
    final double snapped = nearCenter ? 0.5 : clamped;
    if (nearCenter && !_wasSnappedCenter) {
      V3HapticsBridge.trigger('light_tap');
    }
    _wasSnappedCenter = nearCenter;
    if ((snapped - _splitRatioNotifier.value).abs() > 0.0005) {
      _splitRatioNotifier.value = snapped;
    }
  }

  String _yearBadge(PhotoItem photo, {required String fallback}) {
    final String raw = photo.dateLabel.trim();
    if (raw.length >= 4 && int.tryParse(raw.substring(0, 4)) != null) {
      return '${raw.substring(0, 4)} · $fallback';
    }
    return fallback;
  }

  Widget _buildPhotoLayer(PhotoItem photo, GalleryThemePack pack) {
    if (photo.assetPath.trim().isEmpty) {
      return ColoredBox(
        color: pack.surfaceSecondary,
        child: Center(
          child: Icon(
            Icons.broken_image_outlined,
            size: 28,
            color: pack.textSecondary,
          ),
        ),
      );
    }
    return ColoredBox(
      color: pack.surfaceSecondary,
      child: Image(
        image: PhotoImageProviders.cover(photo.assetPath, cacheWidth: 1200),
        fit: BoxFit.contain,
        alignment: photo.smartAlignment,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => Center(
          child: Icon(
            Icons.broken_image_outlined,
            size: 28,
            color: pack.textSecondary,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final GalleryThemePack pack = widget.theme.pack;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final PhotoItem leftPhoto = _swapped ? widget.photoB : widget.photoA;
    final PhotoItem rightPhoto = _swapped ? widget.photoA : widget.photoB;
    final String leftLabel = _yearBadge(
      leftPhoto,
      fallback: _swapped
          ? widget.rightFallbackLabel
          : widget.leftFallbackLabel,
    );
    final String rightLabel = _yearBadge(
      rightPhoto,
      fallback: _swapped
          ? widget.leftFallbackLabel
          : widget.rightFallbackLabel,
    );

    return OpticalSurfaceCard(
      key: const Key('inline_curtain_stage'),
      theme: widget.theme,
      color: pack.cardSurface,
      borderRadius: 20,
      borderColor: pack.cardBorder,
      borderWidth: 0.7,
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final double w = math.max(0.0, constraints.maxWidth);
                  final double h = math.max(0.0, constraints.maxHeight);
                  final double badgeHideMargin = math.min(
                    w * 0.36,
                    math.max(82.0, w * 0.24),
                  );
                  return ValueListenableBuilder<double>(
                    valueListenable: _splitRatioNotifier,
                    builder: (context, splitRatio, _) {
                      final double dividerX = w * splitRatio;
                      final double dividerLeft = (dividerX - 0.8).clamp(
                        0.0,
                        math.max(0.0, w - 1.6),
                      );
                      final double handleLeft = (dividerX - 18.0).clamp(
                        4.0,
                        math.max(4.0, w - 40.0),
                      );
                      final double handleTop = (h / 2.0 - 18.0).clamp(
                        4.0,
                        math.max(4.0, h - 40.0),
                      );
                      final bool hideLeft = dividerX < badgeHideMargin;
                      final bool hideRight = (w - dividerX) < badgeHideMargin;

                      return GestureDetector(
                        key: const Key('inline_curtain_drag_surface'),
                        behavior: HitTestBehavior.opaque,
                        onHorizontalDragUpdate: (details) {
                          if (w <= 0) return;
                          _updateSplit(
                            _splitRatioNotifier.value + details.delta.dx / w,
                          );
                        },
                        onTapDown: (details) {
                          if (w <= 0) return;
                          _updateSplit(details.localPosition.dx / w);
                        },
                        child: Stack(
                          fit: StackFit.expand,
                          children: <Widget>[
                            _buildPhotoLayer(rightPhoto, pack),
                            ClipRect(
                              clipper: _InlineCurtainClipper(splitRatio),
                              child: _buildPhotoLayer(leftPhoto, pack),
                            ),
                            Positioned(
                              left: 10,
                              top: 10,
                              child: AnimatedOpacity(
                                duration: reduceMotion
                                    ? Duration.zero
                                    : AppMotion.quickSwitch,
                                opacity: hideLeft ? 0.0 : 1.0,
                                child: _InlinePlateBadge(label: leftLabel),
                              ),
                            ),
                            Positioned(
                              right: 10,
                              top: 10,
                              child: AnimatedOpacity(
                                duration: reduceMotion
                                    ? Duration.zero
                                    : AppMotion.quickSwitch,
                                opacity: hideRight ? 0.0 : 1.0,
                                child: _InlinePlateBadge(label: rightLabel),
                              ),
                            ),
                            Positioned(
                              left: dividerLeft,
                              top: 0,
                              bottom: 0,
                              child: Container(
                                width: 1.6,
                                decoration: const BoxDecoration(
                                  color: Color(0xEBFFFFFF),
                                  boxShadow: <BoxShadow>[
                                    BoxShadow(
                                      color: Color(0x55000000),
                                      blurRadius: 4,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            Positioned(
                              left: handleLeft,
                              top: handleTop,
                              child: Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: pack.cardSurface.withValues(
                                    alpha: 0.94,
                                  ),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: pack.cardBorder,
                                    width: 0.8,
                                  ),
                                ),
                                child: Icon(
                                  Icons.unfold_more_rounded,
                                  size: 16,
                                  color: pack.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '$leftLabel  /  $rightLabel · 左右拖动卷帘对比',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: pack.textSecondary,
                    fontSize: 11.8,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SpringPressable(
                key: const Key('inline_curtain_swap_btn'),
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  setState(() => _swapped = !_swapped);
                },
                borderRadius: 999,
                rippleColor: widget.theme.accent,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 36),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: widget.theme.surfaceSecondary,
                      border: Border.all(
                        color: pack.cardBorder,
                        width: 0.7,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.swap_horiz_rounded,
                          size: 15,
                          color: pack.textPrimary,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '互换前后',
                          style: ThemeTypography.metaStyle(
                            color: pack.textPrimary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _InlineCurtainClipper extends CustomClipper<Rect> {
  const _InlineCurtainClipper(this.fraction);

  final double fraction;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * fraction.clamp(0.0, 1.0), size.height);

  @override
  bool shouldReclip(covariant _InlineCurtainClipper oldClipper) =>
      oldClipper.fraction != fraction;
}

class _InlinePlateBadge extends StatelessWidget {
  const _InlinePlateBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xA6171615),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0x33FFFFFF), width: 0.6),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: ThemeTypography.numeralStyle(
          color: const Color(0xFFFAF8F5),
          fontSize: 11.0,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// 同台可切换的「双图并排 5x 同步缩放微距对比」画布，供时光卷帘页原地切换到细节微距对比。
class InlineSideBySideCompareCanvas extends StatefulWidget {
  const InlineSideBySideCompareCanvas({
    super.key,
    required this.theme,
    required this.photoA,
    required this.photoB,
    this.labelA = '昔日',
    this.labelB = '今朝',
  });

  final AdaptivePhotoTheme theme;
  final PhotoItem photoA;
  final PhotoItem photoB;
  final String labelA;
  final String labelB;

  @override
  State<InlineSideBySideCompareCanvas> createState() =>
      _InlineSideBySideCompareCanvasState();
}

class _InlineSideBySideCompareCanvasState
    extends State<InlineSideBySideCompareCanvas> {
  final TransformationController _ctrlA = TransformationController();
  final TransformationController _ctrlB = TransformationController();
  bool _isSyncing = false;
  bool _topBottom = false;

  @override
  void initState() {
    super.initState();
    _ctrlA.addListener(_syncFromA);
    _ctrlB.addListener(_syncFromB);
  }

  @override
  void dispose() {
    _ctrlA.removeListener(_syncFromA);
    _ctrlB.removeListener(_syncFromB);
    _ctrlA.dispose();
    _ctrlB.dispose();
    super.dispose();
  }

  void _syncFromA() => _mirror(_ctrlA, _ctrlB);

  void _syncFromB() => _mirror(_ctrlB, _ctrlA);

  void _mirror(TransformationController src, TransformationController dst) {
    if (_isSyncing) return;
    final a = src.value.storage;
    final b = dst.value.storage;
    var equal = true;
    for (var i = 0; i < 16; i++) {
      if ((a[i] - b[i]).abs() > 1e-9) {
        equal = false;
        break;
      }
    }
    if (equal) return;
    _isSyncing = true;
    try {
      dst.value = Matrix4.copy(src.value);
    } finally {
      _isSyncing = false;
    }
  }

  void _resetZoom() {
    V3HapticsBridge.trigger('light_tap');
    _isSyncing = true;
    try {
      _ctrlA.value = Matrix4.identity();
      _ctrlB.value = Matrix4.identity();
    } finally {
      _isSyncing = false;
    }
  }

  Widget _buildPane(
    PhotoItem photo,
    String label,
    TransformationController ctrl,
    double logicalW,
    double dpr,
  ) {
    final pack = widget.theme.pack;
    return OpticalSurfaceCard(
      theme: widget.theme,
      color: pack.surfaceSecondary,
      borderRadius: 16,
      borderColor: pack.cardBorder,
      borderWidth: 0.7,
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          GestureDetector(
            onDoubleTap: _resetZoom,
            child: InteractiveViewer(
              transformationController: ctrl,
              minScale: 1.0,
              maxScale: 5.0,
              boundaryMargin: const EdgeInsets.all(24),
              child: SizedBox.expand(
                child: photo.assetPath.trim().isEmpty
                    ? Center(
                        child: Icon(
                          Icons.broken_image_outlined,
                          size: 28,
                          color: pack.textSecondary,
                        ),
                      )
                    : Image(
                        image: PhotoImageProviders.fullScreen(
                          photo.assetPath,
                          logicalScreenWidth: logicalW,
                          devicePixelRatio: dpr,
                        ),
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => Center(
                          child: Icon(
                            Icons.broken_image_outlined,
                            size: 28,
                            color: pack.textSecondary,
                          ),
                        ),
                      ),
              ),
            ),
          ),
          Positioned(
            left: 8,
            top: 8,
            child: _InlinePlateBadge(label: label),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Size sz = MediaQuery.sizeOf(context);
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final double decodeW = _topBottom ? sz.width : sz.width * 0.5;
    return Column(
      key: const Key('inline_side_by_side_stage'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '双指最高 5× 同步放大微距对比 · 双击复原',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: widget.theme.textSecondary,
                    fontSize: 11.4,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SpringPressable(
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  setState(() => _topBottom = !_topBottom);
                },
                borderRadius: 999,
                rippleColor: widget.theme.accent,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 34),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: widget.theme.surfaceSecondary,
                      border: Border.all(
                        color: widget.theme.cardBorderColor,
                        width: 0.7,
                      ),
                    ),
                    child: Text(
                      _topBottom ? '切换左右' : '切换上下',
                      style: ThemeTypography.metaStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 11.2,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: _topBottom
              ? Column(
                  children: <Widget>[
                    Expanded(
                      child: _buildPane(
                        widget.photoA,
                        widget.labelA,
                        _ctrlA,
                        decodeW,
                        dpr,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: _buildPane(
                        widget.photoB,
                        widget.labelB,
                        _ctrlB,
                        decodeW,
                        dpr,
                      ),
                    ),
                  ],
                )
              : Row(
                  children: <Widget>[
                    Expanded(
                      child: _buildPane(
                        widget.photoA,
                        widget.labelA,
                        _ctrlA,
                        decodeW,
                        dpr,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _buildPane(
                        widget.photoB,
                        widget.labelB,
                        _ctrlB,
                        decodeW,
                        dpr,
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }
}
