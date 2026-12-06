import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/diagnostic_log_service.dart';
import '../services/media_import_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import 'viewer/viewer_display_controller.dart';

/// 打开全屏「昔日今朝」时光拉帘对比页。
Future<void> openTimeCurtainComparePage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required PhotoItem currentPhoto,
  required PhotoItem originPhoto,
}) {
  return Navigator.of(context).push<void>(
    GalleryPageRoute<void>(
      builder: (_) => TimeCurtainComparePage(
        theme: theme,
        currentPhoto: currentPhoto,
        originPhoto: originPhoto,
      ),
    ),
  );
}

class TimeCurtainComparePage extends StatefulWidget {
  const TimeCurtainComparePage({
    super.key,
    required this.theme,
    required this.currentPhoto,
    required this.originPhoto,
  });

  final AdaptivePhotoTheme theme;
  final PhotoItem currentPhoto;
  final PhotoItem originPhoto;

  @override
  State<TimeCurtainComparePage> createState() => _TimeCurtainComparePageState();
}

class _TimeCurtainComparePageState extends State<TimeCurtainComparePage> {
  final GlobalKey _exportPosterKey = GlobalKey();

  double _splitRatio = 0.5;
  bool _wasSnappedCenter = true;
  bool _swapped = false;
  bool _exporting = false;
  ViewerOrientationLockMode _orientationLock =
      ViewerOrientationLockMode.unlocked;

  @override
  void initState() {
    super.initState();
    unawaited(ViewerDisplayController.acquireHdrColorMode());
    unawaited(ViewerDisplayController.acquireLandscapeSupport());
    _orientationLock = ViewerDisplayController.orientationLockMode;
  }

  @override
  void dispose() {
    unawaited(ViewerDisplayController.releaseLandscapeSupport());
    unawaited(ViewerDisplayController.releaseHdrColorMode());
    super.dispose();
  }

  Future<void> _toggleOrientationLock() async {
    final orientation = MediaQuery.orientationOf(context);
    final next = await ViewerDisplayController.toggleOrientationLock(
      currentOrientation: orientation,
    );
    if (!mounted) return;
    setState(() => _orientationLock = next);
  }

  PhotoItem get _leftPhoto =>
      _swapped ? widget.currentPhoto : widget.originPhoto;
  PhotoItem get _rightPhoto =>
      _swapped ? widget.originPhoto : widget.currentPhoto;

  String _yearBadge(PhotoItem photo, {required String fallback}) {
    final raw = photo.dateLabel.trim();
    if (raw.length >= 4 && int.tryParse(raw.substring(0, 4)) != null) {
      return '${raw.substring(0, 4)} · $fallback';
    }
    return fallback;
  }

  void _updateSplit(double nextRaw) {
    final clamped = nextRaw.clamp(0.06, 0.94);
    const snapTolerance = 0.018;
    final nearCenter = (clamped - 0.5).abs() <= snapTolerance;
    final snapped = nearCenter ? 0.5 : clamped;
    if (nearCenter && !_wasSnappedCenter) {
      V3HapticsBridge.trigger('light_tap');
    }
    _wasSnappedCenter = nearCenter;
    if ((snapped - _splitRatio).abs() > 0.0005) {
      setState(() => _splitRatio = snapped);
    }
  }

  Future<void> _exportComparisonCard({required bool share}) async {
    if (_exporting) return;
    V3HapticsBridge.trigger('glass_switch');
    setState(() => _exporting = true);
    File? tempFile;
    var handedToShare = false;
    try {
      await WidgetsBinding.instance.endOfFrame;
      final boundary =
          _exportPosterKey.currentContext?.findRenderObject()
              as RenderRepaintBoundary?;
      if (boundary == null) {
        if (mounted) {
          GlassToast.show(
            context,
            '对比卡片尚未就绪，请稍后再试',
            theme: widget.theme,
            icon: Icons.info_outline_rounded,
          );
        }
        return;
      }
      final Size logicalSize = boundary.size;
      final double longestEdge = math.max(
        logicalSize.width,
        logicalSize.height,
      );
      final double pixelRatio = longestEdge > 0
          ? (2400.0 / longestEdge).clamp(1.25, 2.5)
          : 2.0;
      final ui.Image image = await boundary.toImage(pixelRatio: pixelRatio);
      Uint8List? bytes;
      try {
        final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
        if (byteData != null) {
          bytes = byteData.buffer.asUint8List(
            byteData.offsetInBytes,
            byteData.lengthInBytes,
          );
        }
      } finally {
        image.dispose();
      }
      if (bytes == null || bytes.isEmpty) {
        throw StateError('Unable to encode comparison PNG');
      }
      final ts = DateTime.now().millisecondsSinceEpoch;
      final fileName = 'withyou_time_curtain_$ts.png';
      final exportDir = Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}shared_postcards',
      );
      await exportDir.create(recursive: true);
      unawaited(_pruneStaleSharedExports(exportDir));
      tempFile = File(
        '${exportDir.path}${Platform.pathSeparator}$fileName',
      );
      await tempFile.writeAsBytes(bytes, flush: true);

      if (share) {
        handedToShare = true;
      }
      final result = share
          ? await MediaImportService.instance.shareFile(
              tempFile.path,
              mimeType: 'image/png',
              fileName: fileName,
              text: '昔日今朝 · 与你同框',
            )
          : await MediaImportService.instance.saveFileToGallery(
              tempFile.path,
              displayName: fileName,
              mimeType: 'image/png',
            );
      if (share && !result.ok) {
        handedToShare = false;
      }

      if (!mounted) return;
      if (result.ok) {
        GlassToast.show(
          context,
          share ? '已唤起系统分享' : '高清对比长卡已保存至系统相册',
          theme: widget.theme,
          icon: Icons.check_circle_outline_rounded,
        );
      } else {
        GlassToast.show(
          context,
          DiagnosticLogService.describeStructuredError(result.errorCode),
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } catch (_) {
      handedToShare = false;
      if (mounted) {
        GlassToast.show(
          context,
          '导出对比卡片失败，请重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (!handedToShare && tempFile != null) {
        try {
          if (await tempFile.exists()) {
            await tempFile.delete();
          }
        } catch (_) {}
      }
      if (mounted) {
        setState(() => _exporting = false);
      }
    }
  }

  Future<void> _pruneStaleSharedExports(Directory dir) async {
    try {
      final cutoff = DateTime.now().subtract(const Duration(minutes: 10));
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final stat = await entity.stat();
        if (stat.modified.isBefore(cutoff)) {
          await entity.delete().catchError((Object _) => entity);
        }
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final pack = theme.pack;
    final leftLabel = _yearBadge(_leftPhoto, fallback: _swapped ? '今朝' : '昔日');
    final rightLabel = _yearBadge(
      _rightPhoto,
      fallback: _swapped ? '昔日' : '今朝',
    );
    final percentLeft = (_splitRatio * 100).round();

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: theme.statusBarIconBrightness,
        statusBarBrightness: theme.isLight ? Brightness.light : Brightness.dark,
        systemNavigationBarColor: pack.canvasBase,
        systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
      ),
      child: Scaffold(
        key: const Key('time_curtain_compare_page'),
        backgroundColor: pack.canvasBase,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            // 极净顶栏
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 12, 8),
              child: Row(
                children: <Widget>[
                  IconButton(
                    key: const Key('time_curtain_close_btn'),
                    tooltip: '返回',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(
                      Icons.arrow_back_ios_new_rounded,
                      size: 19,
                      color: pack.textPrimary,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      '昔日今朝',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: pack.textPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Semantics(
                    button: true,
                    toggled: _orientationLock.isLocked,
                    label: _orientationLock.isLocked
                        ? '${_orientationLock.label}，点按解锁横屏'
                        : '锁定当前屏幕方向',
                    child: IconButton(
                      key: const Key('time_curtain_orientation_lock_btn'),
                      tooltip: _orientationLock.label,
                      onPressed: () {
                        V3HapticsBridge.trigger('light_tap');
                        unawaited(_toggleOrientationLock());
                      },
                      icon: Icon(
                        _orientationLock.isLocked
                            ? Icons.screen_lock_rotation_rounded
                            : Icons.screen_rotation_rounded,
                        size: 18,
                        color: _orientationLock.isLocked
                            ? pack.accent
                            : pack.textSecondary,
                      ),
                    ),
                  ),
                  SpringPressable(
                    key: const Key('time_curtain_swap_btn'),
                    onTap: () {
                      V3HapticsBridge.trigger('light_tap');
                      setState(() => _swapped = !_swapped);
                    },
                    borderRadius: 999,
                    rippleColor: pack.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6.5,
                      ),
                      decoration: BoxDecoration(
                        color: pack.cardSurface,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: pack.cardBorder,
                          width: 0.6,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            Icons.swap_horiz_rounded,
                            size: 16,
                            color: pack.textPrimary,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '互换',
                            style: ThemeTypography.metaStyle(
                              color: pack.textPrimary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // 中央可拖动时光拉帘画布（同时作为高清对比卡片导出源）
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                child: RepaintBoundary(
                  key: _exportPosterKey,
                  child: OpticalSurfaceCard(
                    theme: theme,
                    color: pack.cardSurface,
                    borderRadius: 22,
                    borderColor: pack.cardBorder,
                    borderWidth: 0.6,
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: LayoutBuilder(
                              builder: (context, constraints) {
                                final w = constraints.maxWidth;
                                final h = constraints.maxHeight;
                                final dividerX = w * _splitRatio;

                                return GestureDetector(
                                  key: const Key('time_curtain_drag_surface'),
                                  behavior: HitTestBehavior.opaque,
                                  onHorizontalDragUpdate: (details) {
                                    if (w <= 0) return;
                                    _updateSplit(
                                      _splitRatio + details.delta.dx / w,
                                    );
                                  },
                                  onTapDown: (details) {
                                    if (w <= 0) return;
                                    _updateSplit(details.localPosition.dx / w);
                                  },
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: <Widget>[
                                      // 底层：右侧照片（今朝）
                                      _buildPhotoLayer(_rightPhoto, pack),
                                      // 顶层：左侧照片（昔日），按拉帘比例裁剪
                                      ClipRect(
                                        clipper: _CurtainLeftClipper(
                                          fraction: _splitRatio,
                                        ),
                                        child: _buildPhotoLayer(
                                          _leftPhoto,
                                          pack,
                                        ),
                                      ),
                                      // 左上角年份铭牌
                                      Positioned(
                                        left: 10,
                                        top: 10,
                                        child: _YearPlateBadge(
                                          badgeKey: const Key(
                                            'time_curtain_left_badge',
                                          ),
                                          label: leftLabel,
                                        ),
                                      ),
                                      // 右上角年份铭牌
                                      Positioned(
                                        right: 10,
                                        top: 10,
                                        child: _YearPlateBadge(
                                          badgeKey: const Key(
                                            'time_curtain_right_badge',
                                          ),
                                          label: rightLabel,
                                        ),
                                      ),
                                      // 垂直发丝中轴线
                                      Positioned(
                                        left: (dividerX - 0.8).clamp(
                                          0.0,
                                          w - 1.6,
                                        ),
                                        top: 0,
                                        bottom: 0,
                                        child: Container(
                                          width: 1.6,
                                          color: const Color(0xEBFFFFFF),
                                        ),
                                      ),
                                      // 中心圆形拉帘手柄
                                      Positioned(
                                        left: (dividerX - 18).clamp(
                                          4.0,
                                          (w - 40).clamp(4.0, w),
                                        ),
                                        top: (h / 2 - 18).clamp(
                                          4.0,
                                          (h - 40).clamp(4.0, h),
                                        ),
                                        child: Container(
                                          key: const Key(
                                            'time_curtain_handle',
                                          ),
                                          width: 36,
                                          height: 36,
                                          decoration: BoxDecoration(
                                            color: pack.cardSurface.withValues(
                                              alpha: 0.94,
                                            ),
                                            shape: BoxShape.circle,
                                            border: Border.all(
                                              color: pack.cardBorder,
                                              width: 0.8,
                                            ),
                                            boxShadow: const <BoxShadow>[
                                              BoxShadow(
                                                color: Color(0x33171615),
                                                blurRadius: 10,
                                                offset: Offset(0, 2),
                                              ),
                                            ],
                                          ),
                                          child: Icon(
                                            Icons.code_rounded,
                                            size: 18,
                                            color: pack.textPrimary,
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
                        const SizedBox(height: 10),
                        // 阳光桌面纯色装裱铭牌底栏
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  '$leftLabel  /  $rightLabel',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: pack.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '$percentLeft% · 与你同框',
                                maxLines: 1,
                                softWrap: false,
                                style: ThemeTypography.numeralStyle(
                                  color: pack.textSecondary,
                                  fontSize: 11.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // 底部导出栏
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 14),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: SpringPressable(
                      key: const Key('time_curtain_save_card_btn'),
                      onTap: _exporting
                          ? null
                          : () => unawaited(_exportComparisonCard(share: false)),
                      borderRadius: 999,
                      rippleColor: pack.accent,
                      child: AnimatedContainer(
                        duration: AppMotion.reduceMotionOf(context)
                            ? Duration.zero
                            : AppMotion.quickSwitch,
                        curve: AppMotion.switchCurve,
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        decoration: BoxDecoration(
                          color: pack.controlActiveBg,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          _exporting ? '正在生成高清长卡…' : '保存对比长卡',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.bodyStyle(
                            color: pack.controlActiveFg,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  SpringPressable(
                    key: const Key('time_curtain_share_card_btn'),
                    onTap: _exporting
                        ? null
                        : () => unawaited(_exportComparisonCard(share: true)),
                    borderRadius: 999,
                    rippleColor: pack.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 11,
                      ),
                      decoration: BoxDecoration(
                        color: pack.cardSurface,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: pack.cardBorder,
                          width: 0.6,
                        ),
                      ),
                      child: Text(
                        '分享',
                        style: ThemeTypography.bodyStyle(
                          color: pack.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  Widget _buildPhotoLayer(PhotoItem photo, GalleryThemePack pack) {
    final ImageProvider provider = PhotoImageProviders.cover(
      photo.assetPath,
      cacheWidth: 1200,
    );
    return ColoredBox(
      color: pack.surfaceSecondary,
      child: Image(
        image: provider,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => Center(
          child: Icon(
            Icons.photo_outlined,
            size: 36,
            color: pack.textSecondary.withValues(alpha: 0.45),
          ),
        ),
      ),
    );
  }
}

class _CurtainLeftClipper extends CustomClipper<Rect> {
  const _CurtainLeftClipper({required this.fraction});

  final double fraction;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * fraction.clamp(0.0, 1.0), size.height);

  @override
  bool shouldReclip(covariant _CurtainLeftClipper oldClipper) =>
      oldClipper.fraction != fraction;
}

class _YearPlateBadge extends StatelessWidget {
  const _YearPlateBadge({
    required this.badgeKey,
    required this.label,
  });

  final Key badgeKey;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: badgeKey,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
      decoration: BoxDecoration(
        color: const Color(0xA6171615),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0x33FFFFFF), width: 0.6),
      ),
      child: Text(
        label,
        maxLines: 1,
        softWrap: false,
        style: ThemeTypography.numeralStyle(
          color: const Color(0xFFFAF8F5),
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
