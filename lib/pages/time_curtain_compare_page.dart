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
import '../theme/app_window_spec.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/gallery_back_button.dart';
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
  bool _isCapturingExport = false;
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

  double _estimatedAspect(PhotoItem photo) {
    final int? w = photo.motionWidth;
    final int? h = photo.motionHeight;
    if (w != null && h != null && w > 0 && h > 0) {
      final int rot = (photo.motionRotation ?? 0) % 360;
      return (rot == 90 || rot == 270) ? (h / w) : (w / h);
    }
    return switch (photo.aspectHint) {
      'landscape' => 4.0 / 3.0,
      'square' => 1.0,
      _ => 3.0 / 4.0,
    };
  }

  double get _safeFrameAspectRatio {
    final double avg =
        (_estimatedAspect(_leftPhoto) + _estimatedAspect(_rightPhoto)) * 0.5;
    if (avg < 0.92) return 3.0 / 4.0;
    if (avg <= 1.08) return 1.0;
    return 4.0 / 3.0;
  }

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
    setState(() {
      _exporting = true;
      _isCapturingExport = true;
    });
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
      if (mounted && _isCapturingExport) {
        setState(() => _isCapturingExport = false);
      }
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
      final exportDir =
          await MediaImportService.instance.resolveExportCacheDirectory();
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
        setState(() {
          _exporting = false;
          _isCapturingExport = false;
        });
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
    final spec = AppWindowSpec.of(context);
    final bool isTablet = spec.isTabletDevice;
    final bool isCompactLandscape = spec.isCompactHeight && spec.isLandscape;
    final bool protectAspectFrame = isTablet || spec.isLandscape;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final leftLabel = _yearBadge(_leftPhoto, fallback: _swapped ? '今朝' : '昔日');
    final rightLabel = _yearBadge(
      _rightPhoto,
      fallback: _swapped ? '昔日' : '今朝',
    );
    final percentLeft = (_splitRatio * 100).round();
    final bool hideLeftBadge = _splitRatio < 0.22;
    final bool hideRightBadge = _splitRatio > 0.78;

    Widget wrapTopBar(Widget bar) {
      if (!isTablet || !spec.contentMaxWidth.isFinite) return bar;
      return Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: spec.contentMaxWidth),
          child: bar,
        ),
      );
    }

    // 外层展示卡片承担圆角与柔和阴影，RepaintBoundary 仅包裹实底纯色画框，消除导出透明缺角
    final Widget posterCard = OpticalSurfaceCard(
      theme: theme,
      color: pack.cardSurface,
      borderRadius: 22,
      borderColor: pack.cardBorder,
      borderWidth: 0.6,
      padding: EdgeInsets.zero,
      child: RepaintBoundary(
        key: _exportPosterKey,
        child: ColoredBox(
          color: pack.cardSurface,
          child: Padding(
            padding: EdgeInsets.all(isCompactLandscape ? 8 : 10),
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
                        final double dividerX = w * _splitRatio;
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

                        return GestureDetector(
                          key: const Key('time_curtain_drag_surface'),
                          behavior: HitTestBehavior.opaque,
                          onHorizontalDragUpdate: (details) {
                            if (w <= 0) return;
                            _updateSplit(_splitRatio + details.delta.dx / w);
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
                                child: _buildPhotoLayer(_leftPhoto, pack),
                              ),
                              // 左上角年份铭牌（拉帘靠近左缘时智能避让淡出）
                              Positioned(
                                left: 10,
                                top: 10,
                                child: IgnorePointer(
                                  ignoring: hideLeftBadge,
                                  child: AnimatedOpacity(
                                    duration: reduceMotion
                                        ? Duration.zero
                                        : AppMotion.quickSwitch,
                                    opacity: hideLeftBadge ? 0.0 : 1.0,
                                    child: _YearPlateBadge(
                                      badgeKey: const Key(
                                        'time_curtain_left_badge',
                                      ),
                                      label: leftLabel,
                                    ),
                                  ),
                                ),
                              ),
                              // 右上角年份铭牌（拉帘靠近右缘时智能避让淡出）
                              Positioned(
                                right: 10,
                                top: 10,
                                child: IgnorePointer(
                                  ignoring: hideRightBadge,
                                  child: AnimatedOpacity(
                                    duration: reduceMotion
                                        ? Duration.zero
                                        : AppMotion.quickSwitch,
                                    opacity: hideRightBadge ? 0.0 : 1.0,
                                    child: _YearPlateBadge(
                                      badgeKey: const Key(
                                        'time_curtain_right_badge',
                                      ),
                                      label: rightLabel,
                                    ),
                                  ),
                                ),
                              ),
                              // 垂直发丝中轴线（双侧柔和微影确保亮景可见）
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
                              // 中心圆形拉帘手柄（导出瞬间自动隐藏防穿帮）
                              if (!_isCapturingExport)
                                Positioned(
                                  left: handleLeft,
                                  top: handleTop,
                                  child: Container(
                                    key: const Key('time_curtain_handle'),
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
                                    child: Transform.rotate(
                                      angle: math.pi / 2,
                                      child: Icon(
                                        Icons.unfold_more_rounded,
                                        size: 19,
                                        color: pack.textPrimary,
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
                SizedBox(height: isCompactLandscape ? 6 : 10),
                // 阳光桌面纯色装裱铭牌底栏（导出时隐藏实时百分比改印静谧落款）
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
                            fontSize: isCompactLandscape ? 11.5 : 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _isCapturingExport
                            ? '昔日今朝 · 与你同框'
                            : '$percentLeft% · 与你同框',
                        maxLines: 1,
                        softWrap: false,
                        style: ThemeTypography.numeralStyle(
                          color: pack.textSecondary,
                          fontSize: isCompactLandscape ? 11 : 11.5,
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
    );

    final Widget stageBody = protectAspectFrame
        ? Padding(
            padding: EdgeInsets.fromLTRB(
              isTablet ? spec.horizontalPadding : 12,
              isCompactLandscape ? 2 : 6,
              isTablet ? spec.horizontalPadding : (isCompactLandscape ? 8 : 12),
              isCompactLandscape ? 8 : 12,
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final double availW = math.max(0.0, constraints.maxWidth);
                final double availH = math.max(0.0, constraints.maxHeight);
                final double chromeVertical = isCompactLandscape ? 40.0 : 52.0;
                final double frameHorizontalPad =
                    isCompactLandscape ? 16.0 : 20.0;
                final double imgH = math.max(80.0, availH - chromeVertical);
                final double targetRatio = _safeFrameAspectRatio;
                final double idealW = imgH * targetRatio + frameHorizontalPad;
                final double maxBoundW = math.max(
                  0.0,
                  math.min(920.0, availW),
                );
                final double minBoundW = math.min(260.0, maxBoundW);
                final double safeW = idealW.clamp(minBoundW, maxBoundW);
                return Center(
                  child: SizedBox(
                    key: const Key('time_curtain_aspect_guard'),
                    width: safeW,
                    height: availH,
                    child: posterCard,
                  ),
                );
              },
            ),
          )
        : Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
            child: posterCard,
          );

    Widget buildSaveButton({bool compact = false}) {
      return SpringPressable(
        key: const Key('time_curtain_save_card_btn'),
        onTap: _exporting
            ? null
            : () => unawaited(_exportComparisonCard(share: false)),
        borderRadius: 999,
        rippleColor: pack.accent,
        child: AnimatedContainer(
          duration: reduceMotion ? Duration.zero : AppMotion.quickSwitch,
          curve: AppMotion.switchCurve,
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 14 : 16,
            vertical: compact ? 9.5 : 11,
          ),
          decoration: BoxDecoration(
            color: pack.controlActiveBg,
            borderRadius: BorderRadius.circular(999),
          ),
          alignment: Alignment.center,
          child: Text(
            _exporting ? '正在生成…' : '保存对比长卡',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.bodyStyle(
              color: pack.controlActiveFg,
              fontSize: compact ? 12.5 : 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      );
    }

    Widget buildShareButton({bool compact = false}) {
      return SpringPressable(
        key: const Key('time_curtain_share_card_btn'),
        onTap: _exporting
            ? null
            : () => unawaited(_exportComparisonCard(share: true)),
        borderRadius: 999,
        rippleColor: pack.accent,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 14 : 18,
            vertical: compact ? 9.5 : 11,
          ),
          decoration: BoxDecoration(
            color: pack.cardSurface,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: pack.cardBorder,
              width: 0.6,
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            '分享',
            style: ThemeTypography.bodyStyle(
              color: pack.textPrimary,
              fontSize: compact ? 12.5 : 13.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      );
    }

    Widget buildSwapButton({bool expand = false}) {
      return SpringPressable(
        key: const Key('time_curtain_swap_btn'),
        onTap: () {
          V3HapticsBridge.trigger('light_tap');
          setState(() => _swapped = !_swapped);
        },
        borderRadius: 999,
        rippleColor: pack.accent,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: 12,
            vertical: expand ? 9.5 : 6.5,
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
            mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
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
      );
    }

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
              wrapTopBar(
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    isTablet ? spec.horizontalPadding - 8 : 8,
                    isCompactLandscape ? 2 : 6,
                    isTablet ? spec.horizontalPadding : 12,
                    isCompactLandscape ? 2 : 8,
                  ),
                  child: Row(
                    children: <Widget>[
                      GalleryBackButton(
                        key: const Key('time_curtain_close_btn'),
                        theme: theme,
                        onTap: () => Navigator.of(context).pop(),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          '昔日今朝',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.sectionHeadingStyle(
                            color: pack.textPrimary,
                            fontSize: isCompactLandscape ? 15.5 : 17,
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
                      if (!isCompactLandscape) buildSwapButton(),
                    ],
                  ),
                ),
              ),
              if (isCompactLandscape)
                // 矮横屏（844×390 / 915×412）：左全高拉帘画布 + 右紧凑动作轨，释放全部垂直高度
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Expanded(child: stageBody),
                      SizedBox(
                        width: math.min(200.0, spec.width * 0.28),
                        child: Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(4, 4, 14, 8),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                buildSwapButton(expand: true),
                                const SizedBox(height: 10),
                                buildSaveButton(compact: true),
                                const SizedBox(height: 10),
                                buildShareButton(compact: true),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else ...<Widget>[
                // 中央可拖动时光拉帘画布（同时作为高清对比卡片导出源）
                Expanded(child: stageBody),
                // 底部导出栏
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    isTablet ? spec.horizontalPadding : 16,
                    2,
                    isTablet ? spec.horizontalPadding : 16,
                    spec.isCompactHeight ? 8 : 14,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: protectAspectFrame ? 520.0 : double.infinity,
                      ),
                      child: Row(
                        children: <Widget>[
                          Expanded(child: buildSaveButton()),
                          const SizedBox(width: 10),
                          buildShareButton(),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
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
        alignment: photo.smartAlignment,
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
