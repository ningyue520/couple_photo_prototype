import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/memory_interaction_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';
import 'compare/unified_photo_compare_stage.dart';
import 'viewer/viewer_display_controller.dart';

/// V7.0 双图同步 5x 放大对比页。
///
/// 核心能力：
/// - 根据两张照片平均宽高比自适应默认「上下 / 左右」分屏，支持一键切换；
/// - 双侧独立 [TransformationController] 支持最高 5x 放大检视细节；
/// - 同步缩放模式采用布尔重入锁 + Matrix4 相等短路，彻底杜绝双向回调死循环；
/// - 完整消费五维高定主题与表面材质，全页零全屏实时高斯模糊，窄屏大字零溢出。
class PhotoComparePage extends StatefulWidget {
  const PhotoComparePage({
    super.key,
    required this.photoA,
    required this.photoB,
    required this.libraryStore,
    required this.interactionStore,
    this.albumId,
    this.onEliminate,
  });

  final PhotoItem photoA;
  final PhotoItem photoB;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final String? albumId;
  final FutureOr<void> Function(PhotoItem)? onEliminate;

  @override
  State<PhotoComparePage> createState() => _PhotoComparePageState();
}

class _PhotoComparePageState extends State<PhotoComparePage> {
  final TransformationController _controllerA = TransformationController();
  final TransformationController _controllerB = TransformationController();
  final ValueNotifier<double> _zoomScaleNotifier = ValueNotifier<double>(1.0);

  late bool _isTopBottomLayout;
  bool _userChoseLayout = false;
  bool _syncZoom = true;
  bool _isSyncingTransform = false;
  bool _eliminating = false;
  PhotoCompareStageMode _stageMode = PhotoCompareStageMode.sideBySide;
  ViewerOrientationLockMode _orientationLock =
      ViewerOrientationLockMode.unlocked;

  @override
  void initState() {
    super.initState();
    final double avgRatio =
        (_estimatedAspectRatio(widget.photoA) +
            _estimatedAspectRatio(widget.photoB)) /
        2.0;
    _isTopBottomLayout = avgRatio > 1.05;
    _controllerA.addListener(_syncFromA);
    _controllerB.addListener(_syncFromB);
    unawaited(ViewerDisplayController.acquireHdrColorMode());
    unawaited(ViewerDisplayController.acquireLandscapeSupport());
    _orientationLock = ViewerDisplayController.orientationLockMode;
  }

  @override
  void dispose() {
    unawaited(ViewerDisplayController.releaseLandscapeSupport());
    unawaited(ViewerDisplayController.releaseHdrColorMode());
    _controllerA.removeListener(_syncFromA);
    _controllerB.removeListener(_syncFromB);
    _controllerA.dispose();
    _controllerB.dispose();
    _zoomScaleNotifier.dispose();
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

  double _estimatedAspectRatio(PhotoItem photo) {
    final int? w = photo.motionWidth;
    final int? h = photo.motionHeight;
    if (w != null && h != null && w > 0 && h > 0) {
      final int rot = (photo.motionRotation ?? 0) % 360;
      if (rot == 90 || rot == 270) {
        return h / w;
      }
      return w / h;
    }
    switch (photo.aspectHint) {
      case 'landscape':
        return 4 / 3;
      case 'square':
        return 1.0;
      default:
        return 3 / 4;
    }
  }

  void _syncFromA() => _mirrorTransform(_controllerA, _controllerB);

  void _syncFromB() => _mirrorTransform(_controllerB, _controllerA);

  void _mirrorTransform(
    TransformationController source,
    TransformationController target,
  ) {
    final double scale = source.value.getMaxScaleOnAxis().clamp(1.0, 5.0);
    if ((_zoomScaleNotifier.value - scale).abs() > 0.02) {
      _zoomScaleNotifier.value = scale;
    }
    if (_isSyncingTransform || !_syncZoom) return;
    if (_matricesNearlyEqual(source.value, target.value)) return;

    _isSyncingTransform = true;
    try {
      target.value = Matrix4.copy(source.value);
    } finally {
      _isSyncingTransform = false;
    }
  }

  bool _matricesNearlyEqual(Matrix4 a, Matrix4 b) {
    final sa = a.storage;
    final sb = b.storage;
    for (var i = 0; i < 16; i++) {
      if ((sa[i] - sb[i]).abs() > 1e-9) {
        return false;
      }
    }
    return true;
  }

  void _toggleSyncZoom() {
    V3HapticsBridge.trigger('glass_switch');
    setState(() {
      _syncZoom = !_syncZoom;
    });
    if (_syncZoom && !_matricesNearlyEqual(_controllerA.value, _controllerB.value)) {
      _isSyncingTransform = true;
      try {
        _controllerB.value = Matrix4.copy(_controllerA.value);
      } finally {
        _isSyncingTransform = false;
      }
    }
  }

  void _toggleLayout() {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _userChoseLayout = true;
      _isTopBottomLayout = !_isTopBottomLayout;
    });
  }

  void _resetZoom(TransformationController controller) {
    V3HapticsBridge.trigger('light_tap');
    if (_syncZoom) {
      _isSyncingTransform = true;
      try {
        _controllerA.value = Matrix4.identity();
        _controllerB.value = Matrix4.identity();
      } finally {
        _isSyncingTransform = false;
      }
      _zoomScaleNotifier.value = 1.0;
    } else {
      controller.value = Matrix4.identity();
      _zoomScaleNotifier.value = controller.value
          .getMaxScaleOnAxis()
          .clamp(1.0, 5.0);
    }
  }

  AdaptivePhotoTheme _resolveTheme() {
    final GalleryThemeId effectiveThemeId =
        widget.libraryStore.effectiveGalleryTheme();
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: effectiveThemeId,
      photo: widget.photoA,
      ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
    );
  }

  String _describeTrashFailure(Object error, {required String fallback}) {
    if (error is AlbumDeletionException) {
      if (error.message != null && error.message!.trim().isNotEmpty) {
        return error.message!.trim();
      }
      final cause = error.cause;
      if (cause is String && cause.trim().isNotEmpty) {
        return DiagnosticLogService.describeStructuredError(cause);
      }
      if (cause is StorageFreezeException &&
          cause.errorCode != null &&
          cause.errorCode!.trim().isNotEmpty) {
        return DiagnosticLogService.describeStructuredError(cause.errorCode);
      }
      return error.displayMessage;
    }
    if (error is StorageFreezeException &&
        error.errorCode != null &&
        error.errorCode!.trim().isNotEmpty) {
      return DiagnosticLogService.describeStructuredError(error.errorCode);
    }
    return fallback;
  }

  void _showTrashUndoToast({
    required BuildContext hostContext,
    required AdaptivePhotoTheme theme,
    required String message,
    required String batchId,
  }) {
    var undoRunning = false;
    GlassToast.show(
      hostContext,
      message,
      theme: theme,
      icon: Icons.delete_outline_rounded,
      duration: const Duration(seconds: 5),
      toastKey: const Key('trash_undo_snackbar'),
      actionKey: const Key('trash_undo_action_btn'),
      actionLabel: '撤销',
      showProgressBar: true,
      onAction: () {
        if (undoRunning) return;
        undoRunning = true;
        V3HapticsBridge.trigger('light_tap');
        unawaited(() async {
          try {
            final restored = await widget.libraryStore.restoreTrashBatch(
              batchId,
            );
            if (restored > 0) {
              V3HapticsBridge.trigger('heart_bloom');
            }
          } catch (error) {
            if (hostContext.mounted) {
              GlassToast.show(
                hostContext,
                _describeTrashFailure(
                  error,
                  fallback: '撤销恢复失败，请稍后重试或前往回收站恢复',
                ),
                theme: theme,
                icon: Icons.error_outline_rounded,
                duration: const Duration(seconds: 4),
              );
            }
          } finally {
            undoRunning = false;
          }
        }());
      },
    );
  }

  Future<void> _handleEliminate(PhotoItem target) async {
    if (_eliminating) return;
    setState(() => _eliminating = true);
    V3HapticsBridge.trigger('light_tap');
    final NavigatorState nav = Navigator.of(context);
    final BuildContext stableToastContext =
        Navigator.of(context, rootNavigator: true).overlay?.context ??
        nav.context;
    try {
      final callback = widget.onEliminate;
      if (callback != null) {
        await callback(target);
        if (mounted &&
            ModalRoute.of(context)?.isCurrent == true &&
            nav.canPop()) {
          nav.pop(target);
        }
        return;
      }

      final albumId = widget.albumId;
      if (albumId != null && albumId.isNotEmpty) {
        final theme = _resolveTheme();
        final batchId = await widget.libraryStore.softDeletePhotos(
          albumId: albumId,
          photoIds: <String>[target.id],
        );
        if (!mounted) return;
        if (batchId == null) {
          GlassToast.show(
            context,
            '未找到可淘汰的照片，请重试',
            theme: theme,
            icon: Icons.info_outline_rounded,
          );
          return;
        }
        _showTrashUndoToast(
          hostContext: stableToastContext.mounted
              ? stableToastContext
              : context,
          theme: theme,
          message: '已将淘汰照片移入 30 天回收站',
          batchId: batchId,
        );
        if (ModalRoute.of(context)?.isCurrent == true && nav.canPop()) {
          nav.pop(target);
        }
      } else if (mounted &&
          ModalRoute.of(context)?.isCurrent == true &&
          nav.canPop()) {
        nav.pop(target);
      }
    } catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        _describeTrashFailure(
          error,
          fallback: '淘汰照片未完成，原照片已保留，请重试',
        ),
        theme: _resolveTheme(),
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _eliminating = false);
      } else {
        _eliminating = false;
      }
    }
  }

  String _formatFileSize(int? bytes) {
    if (bytes == null || bytes <= 0) return '';
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).round()} KB';
    }
    return '$bytes B';
  }

  String _buildMetaSummary(PhotoItem photo) {
    final parts = <String>[];
    if (photo.dateLabel.trim().isNotEmpty) {
      parts.add(photo.dateLabel.trim());
    }
    final int? w = photo.motionWidth;
    final int? h = photo.motionHeight;
    if (w != null && h != null && w > 0 && h > 0) {
      parts.add('$w×$h');
    } else if (photo.displayExifTag.trim().isNotEmpty) {
      parts.add(photo.displayExifTag.trim());
    }
    final sizeText = _formatFileSize(photo.fileSizeBytes);
    if (sizeText.isNotEmpty) {
      parts.add(sizeText);
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.libraryStore,
      builder: (context, _) {
        final theme = _resolveTheme();
        final Size mediaSize = MediaQuery.sizeOf(context);
        final double dpr = MediaQuery.devicePixelRatioOf(context);
        final spec = AppWindowSpec.of(context);
        final bool isTablet = spec.isTabletDevice;
        final bool isCompactHeight = spec.isCompactHeight;
        final bool compact = mediaSize.width <= 350;
        final bool isLandscapeViewport =
            isCompactHeight ||
            (mediaSize.width > mediaSize.height && mediaSize.width >= 540);
        final bool effectiveTopBottom = _userChoseLayout
            ? _isTopBottomLayout
            : (isLandscapeViewport ? false : _isTopBottomLayout);
        final bool compactTopBottomSideBar =
            isCompactHeight && effectiveTopBottom;
        final double stageMaxWidth = (isTablet && spec.contentMaxWidth.isFinite)
            ? spec.contentMaxWidth
            : mediaSize.width;
        final double stageHPad = isTablet
            ? spec.horizontalPadding
            : (compact ? 8.0 : 12.0);
        final double stageGap = isTablet ? 12.0 : (compact ? 6.0 : 8.0);
        final double effectiveStageW = math.max(
          200.0,
          math.min(mediaSize.width, stageMaxWidth) - stageHPad * 2,
        );
        final double paneDecodeWidth = effectiveTopBottom
            ? math.max(
                140.0,
                effectiveStageW - (compactTopBottomSideBar ? 136.0 : 0.0),
              )
            : math.max(120.0, (effectiveStageW - stageGap) * 0.5);

        Widget wrapStage(Widget child) {
          if (!isTablet || !spec.contentMaxWidth.isFinite) return child;
          return Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: spec.contentMaxWidth),
              child: child,
            ),
          );
        }

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: theme.isLight
                ? Brightness.dark
                : Brightness.light,
            statusBarBrightness: theme.isLight
                ? Brightness.light
                : Brightness.dark,
            systemNavigationBarColor: theme.pack.canvasBase,
            systemNavigationBarIconBrightness: theme.isLight
                ? Brightness.dark
                : Brightness.light,
          ),
          child: PopScope(
            canPop: !_eliminating,
            child: Scaffold(
              backgroundColor: theme.pack.canvasBase,
              body: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  Positioned.fill(
                    child: SurfaceTextureLayer(theme: theme),
                  ),
                  SafeArea(
                    child: Column(
                      children: <Widget>[
                        wrapStage(
                          _buildTopBar(
                            theme,
                            compact: compact,
                            isCompactHeight: isCompactHeight,
                            effectiveTopBottom: effectiveTopBottom,
                            horizontalPadding: isTablet
                                ? spec.horizontalPadding
                                : null,
                          ),
                        ),
                        wrapStage(
                          Padding(
                            padding: EdgeInsets.fromLTRB(
                              stageHPad,
                              isCompactHeight ? 0 : 2,
                              stageHPad,
                              isCompactHeight ? 2 : 6,
                            ),
                            child: Align(
                              alignment: Alignment.center,
                              child: PhotoCompareModeSwitcher(
                                mode: _stageMode,
                                theme: theme,
                                onChanged: (nextMode) {
                                  if (nextMode != _stageMode) {
                                    setState(() => _stageMode = nextMode);
                                  }
                                },
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: wrapStage(
                            Padding(
                              padding: EdgeInsets.fromLTRB(
                                stageHPad,
                                isCompactHeight ? 2 : 4,
                                stageHPad,
                                isCompactHeight
                                    ? 6
                                    : (isTablet ? 14 : (compact ? 8 : 12)),
                              ),
                              child: _stageMode == PhotoCompareStageMode.timeCurtain
                                  ? InlineTimeCurtainCanvas(
                                      theme: theme,
                                      photoA: widget.photoA,
                                      photoB: widget.photoB,
                                    )
                                  : SizedBox.expand(
                                      key: const Key('compare_stage'),
                                      child: effectiveTopBottom
                                    ? Column(
                                        children: <Widget>[
                                          Expanded(
                                            child: _buildComparePane(
                                              label: 'A',
                                              photo: widget.photoA,
                                              controller: _controllerA,
                                              eliminateKey: const Key(
                                                'compare_eliminate_a_btn',
                                              ),
                                              theme: theme,
                                              compact: compact,
                                              isTablet: isTablet,
                                              sideChrome:
                                                  compactTopBottomSideBar,
                                              logicalScreenWidth:
                                                  paneDecodeWidth,
                                              devicePixelRatio: dpr,
                                            ),
                                          ),
                                          SizedBox(height: stageGap),
                                          Expanded(
                                            child: _buildComparePane(
                                              label: 'B',
                                              photo: widget.photoB,
                                              controller: _controllerB,
                                              eliminateKey: const Key(
                                                'compare_eliminate_b_btn',
                                              ),
                                              theme: theme,
                                              compact: compact,
                                              isTablet: isTablet,
                                              sideChrome:
                                                  compactTopBottomSideBar,
                                              logicalScreenWidth:
                                                  paneDecodeWidth,
                                              devicePixelRatio: dpr,
                                            ),
                                          ),
                                        ],
                                      )
                                    : Row(
                                        children: <Widget>[
                                          Expanded(
                                            child: _buildComparePane(
                                              label: 'A',
                                              photo: widget.photoA,
                                              controller: _controllerA,
                                              eliminateKey: const Key(
                                                'compare_eliminate_a_btn',
                                              ),
                                              theme: theme,
                                              compact: compact,
                                              isTablet: isTablet,
                                              sideChrome: false,
                                              logicalScreenWidth:
                                                  paneDecodeWidth,
                                              devicePixelRatio: dpr,
                                            ),
                                          ),
                                          SizedBox(width: stageGap),
                                          Expanded(
                                            child: _buildComparePane(
                                              label: 'B',
                                              photo: widget.photoB,
                                              controller: _controllerB,
                                              eliminateKey: const Key(
                                                'compare_eliminate_b_btn',
                                              ),
                                              theme: theme,
                                              compact: compact,
                                              isTablet: isTablet,
                                              sideChrome: false,
                                              logicalScreenWidth:
                                                  paneDecodeWidth,
                                              devicePixelRatio: dpr,
                                            ),
                                          ),
                                        ],
                                      ),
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
      },
    );
  }

  Widget _buildTopBar(
    AdaptivePhotoTheme theme, {
    required bool compact,
    required bool isCompactHeight,
    required bool effectiveTopBottom,
    double? horizontalPadding,
  }) {
    final double hPad = horizontalPadding ?? (compact ? 8 : 12);
    const double pillHeight = 34.0;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          hPad,
          isCompactHeight ? 2 : (compact ? 4 : 6),
          hPad,
          isCompactHeight ? 2 : (compact ? 4 : 6),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final double maxRightToolsWidth = math.max(
              128.0,
              constraints.maxWidth - (compact ? 124.0 : 164.0),
            );
            return Row(
              children: <Widget>[
                GalleryBackButton(
                  theme: theme,
                  enabled: !_eliminating,
                  onTap: () {
                    if (_eliminating) return;
                    V3HapticsBridge.trigger('light_tap');
                    if (ModalRoute.of(context)?.isCurrent == true &&
                        Navigator.of(context).canPop()) {
                      Navigator.of(context).pop();
                    }
                  },
                ),
                SizedBox(width: compact ? 4 : 6),
                Expanded(
                  child: Row(
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          '双图对比',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.sectionHeadingStyle(
                            color: theme.textPrimary,
                            fontSize: compact ? 14 : 15.5,
                          ),
                        ),
                      ),
                      SizedBox(width: compact ? 4 : 8),
                      ValueListenableBuilder<double>(
                        valueListenable: _zoomScaleNotifier,
                        builder: (context, scale, _) {
                          return Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: compact ? 5 : 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.accent.withValues(alpha: 0.14),
                              border: Border.all(
                                color: theme.accent.withValues(alpha: 0.28),
                                width: 0.7,
                              ),
                            ),
                            child: Text(
                              '${scale.toStringAsFixed(1)}×',
                              style: ThemeTypography.numeralStyle(
                                fontSize: compact ? 10.5 : 11.5,
                                color: theme.accent,
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
                SizedBox(width: compact ? 4 : 8),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxRightToolsWidth),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Semantics(
                      button: true,
                      toggled: _orientationLock.isLocked,
                      excludeSemantics: true,
                      label: _orientationLock.isLocked
                          ? '${_orientationLock.label}，点按解除方向锁'
                          : '自动旋转，点按锁定当前方向',
                      child: SpringPressable(
                        key: const Key('compare_orientation_lock_btn'),
                        onTap: () => unawaited(_toggleOrientationLock()),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 44.0,
                            minHeight: 44.0,
                          ),
                          child: Center(
                            child: SizedBox(
                              width: pillHeight,
                              height: pillHeight,
                              child: _buildPureSurface(
                                theme: theme,
                                borderRadius: 999,
                                fillColor: _orientationLock.isLocked
                                    ? theme.pack.controlActiveBg
                                    : theme.glassFillElevated,
                                padding: EdgeInsets.zero,
                                child: Center(
                                  child: Icon(
                                    _orientationLock.isLocked
                                        ? Icons.screen_lock_rotation_rounded
                                        : Icons.screen_rotation_rounded,
                                    size: 15,
                                    color: _orientationLock.isLocked
                                        ? theme.pack.controlActiveFg
                                        : theme.textPrimary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(width: compact ? 3 : 5),
                    Semantics(
                      button: true,
                      excludeSemantics: true,
                      label: effectiveTopBottom
                          ? '当前上下分屏，点按切换左右分屏'
                          : '当前左右分屏，点按切换上下分屏',
                      child: SpringPressable(
                        key: const Key('compare_layout_toggle_btn'),
                        onTap: _toggleLayout,
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 44.0,
                            minHeight: 44.0,
                          ),
                          child: Center(
                            child: SizedBox(
                              height: pillHeight,
                              child: _buildPureSurface(
                                theme: theme,
                                borderRadius: 999,
                                fillColor: theme.glassFillElevated,
                                padding: EdgeInsets.symmetric(
                                  horizontal: compact ? 9 : 11,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Icon(
                                      effectiveTopBottom
                                          ? Icons.splitscreen_rounded
                                          : Icons.view_column_rounded,
                                      size: 14.5,
                                      color: theme.textPrimary,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      effectiveTopBottom ? '上下' : '左右',
                                      style: ThemeTypography.metaStyle(
                                        fontSize: 11.5,
                                        color: theme.textPrimary,
                                        fontWeight: FontWeight.w500,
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
                    SizedBox(width: compact ? 3 : 5),
                    Semantics(
                      button: true,
                      toggled: _syncZoom,
                      excludeSemantics: true,
                      label: _syncZoom
                          ? '同步缩放已开启，点按切换独立缩放'
                          : '独立缩放已开启，点按切换同步缩放',
                      child: SpringPressable(
                        key: const Key('compare_sync_toggle_btn'),
                        onTap: _toggleSyncZoom,
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 44.0,
                            minHeight: 44.0,
                          ),
                          child: Center(
                            child: SizedBox(
                              height: pillHeight,
                              child: _buildPureSurface(
                                theme: theme,
                                borderRadius: 999,
                                fillColor: _syncZoom
                                    ? theme.pack.controlActiveBg
                                    : theme.glassFillElevated,
                                padding: EdgeInsets.symmetric(
                                  horizontal: compact ? 9 : 11,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Icon(
                                      _syncZoom
                                          ? Icons.link_rounded
                                          : Icons.link_off_rounded,
                                      size: 14.5,
                                      color: _syncZoom
                                          ? theme.pack.controlActiveFg
                                          : theme.textSecondary,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      _syncZoom ? '同步缩放' : '独立缩放',
                                      style: ThemeTypography.metaStyle(
                                        fontSize: 11.5,
                                        color: _syncZoom
                                            ? theme.pack.controlActiveFg
                                            : theme.textPrimary,
                                        fontWeight: FontWeight.w500,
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
                  ],
                ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildComparePane({
    required String label,
    required PhotoItem photo,
    required TransformationController controller,
    required Key eliminateKey,
    required AdaptivePhotoTheme theme,
    required bool compact,
    required bool isTablet,
    required bool sideChrome,
    required double logicalScreenWidth,
    required double devicePixelRatio,
  }) {
    final ImageProvider provider = photo.isAnimatedImage
        ? PhotoImageProviders.stillFullScreen(
            photo.assetPath,
            logicalScreenWidth: logicalScreenWidth,
            devicePixelRatio: devicePixelRatio,
          )
        : PhotoImageProviders.fullScreen(
            photo.assetPath,
            logicalScreenWidth: logicalScreenWidth,
            devicePixelRatio: devicePixelRatio,
          );
    final String metaText = _buildMetaSummary(photo);
    final double paneRadius = theme.pack.cardRadius.clamp(12.0, 22.0);

    final Widget imageStage = ColoredBox(
      color: theme.surfaceSecondary,
      child: GestureDetector(
        onDoubleTap: () => _resetZoom(controller),
        child: InteractiveViewer(
          transformationController: controller,
          minScale: 1.0,
          maxScale: 5.0,
          panEnabled: true,
          scaleEnabled: true,
          boundaryMargin: const EdgeInsets.all(24),
          child: SizedBox.expand(
            child: Image(
              image: provider,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              filterQuality: FilterQuality.medium,
              errorBuilder: (context, error, stackTrace) {
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.broken_image_outlined,
                        size: 28,
                        color: theme.textSecondary,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '照片无法预览',
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );

    final Widget labelPill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: theme.accent.withValues(alpha: 0.16),
      ),
      child: Text(
        label,
        style: ThemeTypography.numeralStyle(
          fontSize: 10.5,
          color: theme.accent,
          fontWeight: FontWeight.w600,
        ),
      ),
    );

    Widget buildEliminateChip({bool expand = false}) {
      return Semantics(
        button: true,
        enabled: !_eliminating,
        excludeSemantics: true,
        label: _eliminating ? '正在淘汰照片 $label' : '淘汰照片 $label',
        child: Opacity(
          opacity: _eliminating ? 0.48 : 1.0,
          child: SpringPressable(
            key: eliminateKey,
            onTap: _eliminating ? null : () => unawaited(_handleEliminate(photo)),
            borderRadius: 999,
            rippleColor: theme.dangerColor,
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 8 : (isTablet ? 11 : 10),
                vertical: 5,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: theme.dangerColor.withValues(
                  alpha: theme.isLight ? 0.10 : 0.16,
                ),
                border: Border.all(
                  color: theme.dangerColor.withValues(alpha: 0.34),
                  width: 0.7,
                ),
              ),
              child: Row(
                mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(
                    Icons.delete_outline_rounded,
                    size: 13.5,
                    color: theme.dangerColor,
                  ),
                  const SizedBox(width: 3.5),
                  Flexible(
                    child: Text(
                      _eliminating ? '处理中…' : '淘汰此图',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        fontSize: compact ? 11 : 11.5,
                        color: theme.dangerColor,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return RepaintBoundary(
      child: OpticalSurfaceCard(
        theme: theme,
        color: theme.surfaceSecondary,
        borderRadius: paneRadius,
        borderColor: theme.pack.cardBorder,
        borderWidth: 0.9,
        clipBehavior: Clip.antiAlias,
        child: sideChrome
            // 矮横屏切换为「上下」对比时，将装裱信息与淘汰操作收至右侧边条，保持照片满高不被压扁
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Expanded(child: imageStage),
                  VerticalDivider(
                    width: 0.6,
                    thickness: 0.6,
                    color: theme.dividerColor,
                  ),
                  SizedBox(
                    width: 132.0,
                    child: ColoredBox(
                      color: theme.pack.cardSurface,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        child: MediaQuery.withClampedTextScaling(
                          maxScaleFactor: 1.1,
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  labelPill,
                                  if (metaText.isNotEmpty) ...<Widget>[
                                    const SizedBox(height: 5),
                                    Text(
                                      metaText,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.metaStyle(
                                        fontSize: 10,
                                        color: theme.textSecondary,
                                        height: 1.3,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              buildEliminateChip(expand: true),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Expanded(child: imageStage),
                  Divider(
                    height: 0.6,
                    thickness: 0.6,
                    color: theme.dividerColor,
                  ),
                  // 独立 40dp 装裱底栏：照片主体 100% 无遮挡，元信息与淘汰按钮整齐落位
                  SizedBox(
                    height: 40.0,
                    child: ColoredBox(
                      color: theme.pack.cardSurface,
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: compact ? 8 : 10,
                        ),
                        child: MediaQuery.withClampedTextScaling(
                          maxScaleFactor: 1.12,
                          child: Row(
                            children: <Widget>[
                              labelPill,
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  metaText.isNotEmpty ? metaText : '轻点双击复位缩放',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    fontSize: compact ? 10 : 11,
                                    color: theme.textSecondary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              buildEliminateChip(),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildPureSurface({
    Key? key,
    required AdaptivePhotoTheme theme,
    required Widget child,
    double borderRadius = 22.0,
    Color? fillColor,
    Color? borderColor,
    EdgeInsetsGeometry? padding,
  }) {
    return AnimatedContainer(
      key: key,
      duration: AppMotion.reduceMotionOf(context)
          ? Duration.zero
          : AppMotion.quickSwitch,
      curve: AppMotion.switchCurve,
      child: OpticalSurfaceCard(
        theme: theme,
        color: fillColor ?? theme.cardSurfaceBg,
        borderRadius: borderRadius,
        borderColor: borderColor ?? theme.cardBorderColor,
        borderWidth: theme.cardBorderWidth,
        compact: true,
        padding: padding,
        child: Material(type: MaterialType.transparency, child: child),
      ),
    );
  }
}
