import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/haptics_service.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import 'gallery_modal_sheet.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';

/// 封面自由裁切构图结果（非破坏性，零改动原图文件）。
@immutable
class AlbumCoverCropResult {
  const AlbumCoverCropResult({
    required this.alignmentX,
    required this.alignmentY,
    required this.scale,
  });

  final double alignmentX;
  final double alignmentY;
  final double scale;
}

/// 统一非破坏性相册封面渲染组件：
/// 在 `album_page.dart`、`home_album_cards.dart`、`desk_home_view.dart` 与裁切预览 4 处共用同一套
/// `ClipRect + Transform.scale(scale, alignment) + Image(fit: BoxFit.cover, alignment)` 构图公式。
class AlbumCoverCropImage extends StatelessWidget {
  const AlbumCoverCropImage({
    super.key,
    required this.image,
    required this.album,
    this.coverPhotoOverride,
    this.defaultAlignment = const Alignment(0, -0.22),
    this.errorBuilder,
  });

  final ImageProvider image;
  final AlbumModel album;
  final PhotoItem? coverPhotoOverride;
  final Alignment defaultAlignment;
  final ImageErrorWidgetBuilder? errorBuilder;

  /// 解析最终构图对齐：严格遵守「用户手动裁切 > AI 人脸锚点 > 默认居中/构图」优先级。
  static Alignment resolveEffectiveAlignment({
    required AlbumModel album,
    PhotoItem? coverPhoto,
    Alignment defaultAlignment = Alignment.center,
  }) {
    if (album.hasCustomCoverCrop) {
      return album.coverAlignment;
    }
    final resolvedPhoto = coverPhoto ?? album.coverPhotoOrNull;
    if (resolvedPhoto != null && resolvedPhoto.hasFaceFocus) {
      return resolvedPhoto.smartAlignment;
    }
    return defaultAlignment;
  }

  @override
  Widget build(BuildContext context) {
    final bool hasCustom = album.hasCustomCoverCrop;
    final Alignment effectiveAlignment = resolveEffectiveAlignment(
      album: album,
      coverPhoto: coverPhotoOverride,
      defaultAlignment: defaultAlignment,
    );
    final double effectiveScale = hasCustom
        ? album.coverScale.clamp(1.0, 2.5)
        : 1.0;

    return ClipRect(
      child: Transform.scale(
        scale: effectiveScale,
        alignment: effectiveAlignment,
        child: Image(
          image: image,
          fit: BoxFit.cover,
          alignment: effectiveAlignment,
          gaplessPlayback: true,
          errorBuilder: errorBuilder,
        ),
      ),
    );
  }
}

/// 弹出极净纯色「调整封面构图」自由裁切弹窗（V9.0-M3 `S4`）。
Future<AlbumCoverCropResult?> showAlbumCoverCropSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumModel album,
  PhotoItem? coverPhotoOverride,
}) {
  final cover = coverPhotoOverride ?? album.coverPhotoOrNull;
  if (cover == null) return Future<AlbumCoverCropResult?>.value(null);
  HapticsService.instance.trigger(HapticCue.lightTap);
  return showGalleryModalSheet<AlbumCoverCropResult>(
    context: context,
    theme: theme,
    enableDrag: false,
    showDragHandle: false,
    contentPadding: EdgeInsets.zero,
    maxHeightFactor: 0.94,
    builder: (sheetCtx) {
      return AlbumCoverCropSheet(
        theme: theme,
        album: album,
        coverPhoto: cover,
        onCancel: () {
          if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
          Navigator.of(sheetCtx).pop(null);
        },
        onSave: (result) {
          if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
          HapticsService.instance.trigger(HapticCue.glassSwitch);
          Navigator.of(sheetCtx).pop(result);
        },
      );
    },
  );
}

/// 相册封面自由裁切构图浮卡：
/// - 支持单指拖动与双指缩放调整 `coverAlignmentX/Y`（`[-1, 1]`）与 `coverScale`（`[1.0, 2.5]`）；
/// - 叠加首页主画报（约 3:4）与分册竖卡双比例虚线安全框参考；
/// - 含一键「重置居中」与「保存构图」，严守 `320×568 @1.5x` 零溢出。
class AlbumCoverCropSheet extends StatefulWidget {
  const AlbumCoverCropSheet({
    super.key,
    required this.theme,
    required this.album,
    required this.coverPhoto,
    required this.onCancel,
    required this.onSave,
  });

  final AdaptivePhotoTheme theme;
  final AlbumModel album;
  final PhotoItem coverPhoto;
  final VoidCallback onCancel;
  final ValueChanged<AlbumCoverCropResult> onSave;

  @override
  State<AlbumCoverCropSheet> createState() => _AlbumCoverCropSheetState();
}

class _AlbumCoverCropSheetState extends State<AlbumCoverCropSheet> {
  static const double _minScale = 1.0;
  static const double _maxScale = 2.5;
  // 与展示端 AlbumCoverCropImage.defaultAlignment(0, -0.22) 保持一致，避免未裁切封面打开/重置后反跳位。
  static const double _defaultAlignmentY = -0.22;

  late final ValueNotifier<({double x, double y, double scale})> _cropState;

  double _gestureStartScale = 1.0;
  Offset _lastFocalPoint = Offset.zero;

  @override
  void initState() {
    super.initState();
    final bool hasCustom = widget.album.hasCustomCoverCrop;
    _cropState = ValueNotifier<({double x, double y, double scale})>((
      x: hasCustom ? widget.album.coverAlignmentX.clamp(-1.0, 1.0) : 0.0,
      y: hasCustom
          ? widget.album.coverAlignmentY.clamp(-1.0, 1.0)
          : _defaultAlignmentY,
      scale: hasCustom
          ? widget.album.coverScale.clamp(_minScale, _maxScale)
          : _minScale,
    ));
  }

  @override
  void dispose() {
    _cropState.dispose();
    super.dispose();
  }

  void _resetCenter() {
    HapticsService.instance.trigger(HapticCue.lightTap);
    _cropState.value = (x: 0.0, y: _defaultAlignmentY, scale: _minScale);
  }

  void _handleScaleStart(ScaleStartDetails details) {
    _gestureStartScale = _cropState.value.scale;
    _lastFocalPoint = details.localFocalPoint;
  }

  void _handleScaleUpdate(ScaleUpdateDetails details, Size viewportSize) {
    final Offset delta = details.localFocalPoint - _lastFocalPoint;
    _lastFocalPoint = details.localFocalPoint;

    final current = _cropState.value;
    final double nextScale = (_gestureStartScale * details.scale).clamp(
      _minScale,
      _maxScale,
    );
    final double w = math.max(120.0, viewportSize.width);
    final double h = math.max(120.0, viewportSize.height);
    // 手指右拖让画面内容往右移，对应对齐点向左微移（反向映射符合直觉跟手）
    final double sensitivity = 1.8 / math.sqrt(nextScale);
    final double nextX = (current.x - (delta.dx / w) * sensitivity).clamp(
      -1.0,
      1.0,
    );
    final double nextY = (current.y - (delta.dy / h) * sensitivity).clamp(
      -1.0,
      1.0,
    );

    if ((nextScale - current.scale).abs() > 0.001 ||
        (nextX - current.x).abs() > 0.001 ||
        (nextY - current.y).abs() > 0.001) {
      _cropState.value = (x: nextX, y: nextY, scale: nextScale);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final screenSize = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final bool narrow = screenSize.width <= 345;
    final bool compactH = screenSize.height <= 620;
    final double maxSheetHeight = (screenSize.height * 0.88).clamp(
      340.0,
      680.0,
    );
    final double previewMaxH = compactH
        ? (screenSize.height * 0.34).clamp(152.0, 220.0)
        : (screenSize.height * 0.42).clamp(210.0, 320.0);
    final double previewW = math.min(
      screenSize.width - (narrow ? 56.0 : 72.0),
      previewMaxH * 0.78,
    );
    final double previewH = previewW / 0.75; // 3:4 杂志主画报比例画布
    final double finalH = math.min(previewH, previewMaxH);
    final double finalW = finalH * 0.75;

    final provider = PhotoImageProviders.stillForTier(
      widget.coverPhoto.assetPath,
      tier: PhotoDecodeTier.fullHero,
      logicalScreenWidth: screenSize.width,
      devicePixelRatio: dpr,
      isAnimated: widget.coverPhoto.isAnimatedImage,
      sha256: widget.coverPhoto.sha256,
    );

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            narrow ? 12 : 16,
            0,
            narrow ? 12 : 16,
            14,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxSheetHeight),
            child: OpticalRimOverlay(
              theme: theme,
              borderRadius: 24,
              inset: theme.cardBorderWidth,
              child: Container(
                key: const Key('album_cover_crop_sheet'),
                decoration: BoxDecoration(
                  color: theme.paperFrameBg,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: theme.cardBorderColor,
                    width: theme.cardBorderWidth,
                  ),
                  boxShadow: theme.opticalCardShadows(),
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      narrow ? 14 : 18,
                      10,
                      narrow ? 14 : 18,
                      14,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        // 固定顶栏与交互画布区：脱离外层滚动容器，彻底消除单指上下拖图与滚动的竞争
                        Center(
                          child: Container(
                            width: 34,
                            height: 3.5,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(99),
                              color: theme.dividerColor.withValues(alpha: 0.9),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Text(
                                    '调整封面构图',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.sectionHeadingStyle(
                                      color: theme.textPrimary,
                                      fontSize: 16.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '拖动或双指缩放 · 无损保留原图',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                        ThemeTypography.editorialCaptionStyle(
                                          color: theme.textSecondary,
                                          fontSize: 11.5,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                            SpringPressable(
                              onTap: widget.onCancel,
                              borderRadius: 999,
                              rippleColor: theme.accent,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minWidth: 40,
                                  minHeight: 40,
                                ),
                                child: Center(
                                  widthFactor: 1.0,
                                  heightFactor: 1.0,
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 20,
                                    color: theme.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        SizedBox(height: compactH ? 8 : 14),
                        // 3:4 交互裁切画布 + 双比例虚线安全参考框（ValueNotifier 局部驱动 + RepaintBoundary 隔离）
                        Center(
                          child: SizedBox(
                            width: finalW,
                            height: finalH,
                            child: GestureDetector(
                              key: const Key('album_cover_crop_viewport'),
                              behavior: HitTestBehavior.opaque,
                              onScaleStart: _handleScaleStart,
                              onScaleUpdate: (d) =>
                                  _handleScaleUpdate(d, Size(finalW, finalH)),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(16),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: <Widget>[
                                    ColoredBox(color: theme.surfaceSecondary),
                                    RepaintBoundary(
                                      child: ValueListenableBuilder<
                                        ({double x, double y, double scale})
                                      >(
                                        valueListenable: _cropState,
                                        builder: (context, crop, _) {
                                          final align = Alignment(
                                            crop.x,
                                            crop.y,
                                          );
                                          return ClipRect(
                                            child: Transform.scale(
                                              scale: crop.scale,
                                              alignment: align,
                                              child: Image(
                                                image: provider,
                                                fit: BoxFit.cover,
                                                alignment: align,
                                                gaplessPlayback: true,
                                                errorBuilder: (_, _, _) =>
                                                    ColoredBox(
                                                      color: theme
                                                          .surfaceSecondary,
                                                    ),
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                    // 双比例虚线安全框：外侧主画报 3:4 边界 + 中部宽画报/分册卡片裁切参考（静态隔离重绘）
                                    RepaintBoundary(
                                      child: IgnorePointer(
                                        child: CustomPaint(
                                          painter:
                                              _CoverSafeFrameGuidesPainter(),
                                        ),
                                      ),
                                    ),
                                    // 极克制底部比例图例标签（极端窄画布下自动等比缩微防溢出）
                                    Positioned(
                                      left: 8,
                                      right: 8,
                                      bottom: 8,
                                      child: IgnorePointer(
                                        child: Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.spaceBetween,
                                          children: const <Widget>[
                                            Flexible(
                                              child: FittedBox(
                                                fit: BoxFit.scaleDown,
                                                alignment: Alignment.centerLeft,
                                                child: _GuideTag(
                                                  label: '主画报 3:4',
                                                ),
                                              ),
                                            ),
                                            SizedBox(width: 6),
                                            Flexible(
                                              child: FittedBox(
                                                fit: BoxFit.scaleDown,
                                                alignment:
                                                    Alignment.centerRight,
                                                child: _GuideTag(
                                                  label: '分册安全框',
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(height: compactH ? 6 : 12),
                        // 底部微调控制区：极端矮屏允许独立轻滚，不与上方画布拖拽手势冲突
                        Flexible(
                          child: SingleChildScrollView(
                            physics: const BouncingScrollPhysics(),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                ValueListenableBuilder<
                                  ({double x, double y, double scale})
                                >(
                                  valueListenable: _cropState,
                                  builder: (context, crop, _) {
                                    return Row(
                                      children: <Widget>[
                                        Text(
                                          '缩放 ${crop.scale.toStringAsFixed(2)}×',
                                          maxLines: 1,
                                          softWrap: false,
                                          style: ThemeTypography.monoMetaStyle(
                                            color: theme.textSecondary,
                                            fontSize: 11.2,
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: SliderTheme(
                                            data: SliderTheme.of(context)
                                                .copyWith(
                                                  trackHeight: 2.2,
                                                  thumbShape:
                                                      const RoundSliderThumbShape(
                                                        enabledThumbRadius: 7,
                                                      ),
                                                  overlayShape:
                                                      const RoundSliderOverlayShape(
                                                        overlayRadius: 14,
                                                      ),
                                                  activeTrackColor:
                                                      theme.accent,
                                                  inactiveTrackColor:
                                                      theme.dividerColor,
                                                  thumbColor:
                                                      theme.controlActiveBg,
                                                ),
                                            child: Slider(
                                              key: const Key(
                                                'album_cover_crop_scale_slider',
                                              ),
                                              min: _minScale,
                                              max: _maxScale,
                                              value: crop.scale,
                                              onChanged: (v) {
                                                _cropState.value = (
                                                  x: crop.x,
                                                  y: crop.y,
                                                  scale: v.clamp(
                                                    _minScale,
                                                    _maxScale,
                                                  ),
                                                );
                                              },
                                            ),
                                          ),
                                        ),
                                      ],
                                    );
                                  },
                                ),
                                const SizedBox(height: 6),
                                Row(
                                  children: <Widget>[
                                    Expanded(
                                      child: SpringPressable(
                                        key: const Key(
                                          'album_cover_crop_reset_btn',
                                        ),
                                        onTap: _resetCenter,
                                        borderRadius: 999,
                                        rippleColor: theme.accent,
                                        child: Container(
                                          alignment: Alignment.center,
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 10.5,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(
                                              999,
                                            ),
                                            color: theme.cardSurfaceBg,
                                            border: Border.all(
                                              color: theme.cardBorderColor,
                                              width: theme.cardBorderWidth,
                                            ),
                                          ),
                                          child: Text(
                                            '重置居中',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: ThemeTypography.metaStyle(
                                              color: theme.textPrimary,
                                              fontSize: 13.0,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      flex: 2,
                                      child: SpringPressable(
                                        key: const Key(
                                          'album_cover_crop_save_btn',
                                        ),
                                        onTap: () {
                                          final cur = _cropState.value;
                                          widget.onSave(
                                            AlbumCoverCropResult(
                                              alignmentX: cur.x,
                                              alignmentY: cur.y,
                                              scale: cur.scale,
                                            ),
                                          );
                                        },
                                        borderRadius: 999,
                                        rippleColor: theme.accent,
                                        child: Container(
                                          alignment: Alignment.center,
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 10.5,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(
                                              999,
                                            ),
                                            color: theme.controlActiveBg,
                                          ),
                                          child: Text(
                                            '保存构图',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: ThemeTypography.metaStyle(
                                              color: theme.controlActiveFg,
                                              fontSize: 13.2,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GuideTag extends StatelessWidget {
  const _GuideTag({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2.5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: AppTheme.warmScrimDark.withValues(alpha: 0.54),
      ),
      child: Text(
        label,
        maxLines: 1,
        softWrap: false,
        style: ThemeTypography.monoMetaStyle(
          color: Colors.white.withValues(alpha: 0.92),
          fontSize: 9.5,
        ),
      ),
    );
  }
}

/// 双比例虚线安全参考框画笔（按画布尺寸静态缓存合并后的虚线 Path，杜绝每帧 computeMetrics / extractPath）：
/// 1. 外圈 3:4 主画报内缩安全框；
/// 2. 中部横幅/分册竖卡双比例虚线裁切安全区，同时微描柔和暗边确保亮暗照片皆清晰。
class _CoverSafeFrameGuidesPainter extends CustomPainter {
  static Size? _cachedSize;
  static Path? _cachedOuterDashed;
  static Path? _cachedInnerDashed;

  static void _ensurePaths(Size size) {
    if (_cachedSize == size &&
        _cachedOuterDashed != null &&
        _cachedInnerDashed != null) {
      return;
    }
    _cachedSize = size;
    final outerRect = Rect.fromLTWH(6, 6, size.width - 12, size.height - 12);
    _cachedOuterDashed = _buildDashedPath(
      RRect.fromRectAndRadius(outerRect, const Radius.circular(11)),
      dash: 5.5,
      gap: 4.0,
    );
    final double cardW = size.width - 14;
    final double cardH = (cardW / 1.52).clamp(24.0, size.height - 28);
    final Rect innerRect = Rect.fromCenter(
      center: Offset(size.width * 0.5, size.height * 0.5),
      width: cardW,
      height: cardH,
    );
    _cachedInnerDashed = _buildDashedPath(
      RRect.fromRectAndRadius(innerRect, const Radius.circular(9)),
      dash: 4.0,
      gap: 3.5,
    );
  }

  static Path _buildDashedPath(
    RRect rrect, {
    required double dash,
    required double gap,
  }) {
    final source = Path()..addRRect(rrect);
    final dashed = Path();
    for (final metric in source.computeMetrics()) {
      var dist = 0.0;
      while (dist < metric.length) {
        final next = math.min(dist + dash, metric.length);
        dashed.addPath(metric.extractPath(dist, next), Offset.zero);
        dist += dash + gap;
      }
    }
    return dashed;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    _ensurePaths(size);

    final shadowPaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.28)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;

    final outerPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.72)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.round;

    final innerPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.90)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.round;

    canvas.drawPath(_cachedOuterDashed!, shadowPaint);
    canvas.drawPath(_cachedOuterDashed!, outerPaint);
    canvas.drawPath(_cachedInnerDashed!, shadowPaint);
    canvas.drawPath(_cachedInnerDashed!, innerPaint);
  }

  @override
  bool shouldRepaint(covariant _CoverSafeFrameGuidesPainter oldDelegate) =>
      false;
}
