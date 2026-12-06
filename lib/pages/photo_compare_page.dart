import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/memory_interaction_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';
import 'viewer/viewer_display_controller.dart';

/// V7.0 双图同步 5x 放大对比页。
///
/// 核心能力：
/// - 根据两张照片平均宽高比自适应默认「上下 / 左右」分屏，支持一键切换；
/// - 双侧独立 [TransformationController] 支持最高 5x 放大检视细节；
/// - 同步缩放模式采用布尔重入锁 + Matrix4 相等短路，彻底杜绝双向回调死循环；
/// - 完整消费五维高定主题与表面材质，全页零全屏 BackdropFilter，窄屏大字零溢出。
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
    _eliminating = true;
    V3HapticsBridge.trigger('light_tap');
    try {
      final callback = widget.onEliminate;
      if (callback != null) {
        await callback(target);
        if (mounted && Navigator.of(context).canPop()) {
          Navigator.of(context).pop(target);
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
          hostContext: context,
          theme: theme,
          message: '已将淘汰照片移入 30 天回收站',
          batchId: batchId,
        );
        if (Navigator.of(context).canPop()) {
          Navigator.of(context).pop(target);
        }
      } else if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop(target);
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
      _eliminating = false;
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
        final media = MediaQuery.of(context);
        final bool compact = media.size.width <= 350;
        final bool isLandscapeViewport =
            media.size.width > media.size.height && media.size.width >= 540;
        final bool effectiveTopBottom =
            _userChoseLayout ? _isTopBottomLayout : (isLandscapeViewport ? false : _isTopBottomLayout);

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
                      _buildTopBar(
                        theme,
                        compact: compact,
                        effectiveTopBottom: effectiveTopBottom,
                      ),
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            compact ? 8 : 12,
                            4,
                            compact ? 8 : 12,
                            compact ? 8 : 12,
                          ),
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
                                        logicalScreenWidth: media.size.width,
                                        devicePixelRatio:
                                            media.devicePixelRatio,
                                      ),
                                    ),
                                    SizedBox(height: compact ? 6 : 8),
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
                                        logicalScreenWidth: media.size.width,
                                        devicePixelRatio:
                                            media.devicePixelRatio,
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
                                        logicalScreenWidth: media.size.width,
                                        devicePixelRatio:
                                            media.devicePixelRatio,
                                      ),
                                    ),
                                    SizedBox(width: compact ? 6 : 8),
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
                                        logicalScreenWidth: media.size.width,
                                        devicePixelRatio:
                                            media.devicePixelRatio,
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildTopBar(
    AdaptivePhotoTheme theme, {
    required bool compact,
    required bool effectiveTopBottom,
  }) {
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          compact ? 8 : 14,
          compact ? 4 : 8,
          compact ? 8 : 14,
          compact ? 4 : 6,
        ),
        child: Row(
          children: <Widget>[
            SpringPressable(
              onTap: () {
                V3HapticsBridge.trigger('light_tap');
                if (Navigator.of(context).canPop()) {
                  Navigator.of(context).pop();
                }
              },
              borderRadius: 999,
              rippleColor: theme.accent,
              child: _buildPureSurface(
                theme: theme,
                borderRadius: 999,
                fillColor: theme.glassFillElevated,
                padding: EdgeInsets.all(compact ? 7 : 8.5),
                child: Icon(
                  Icons.arrow_back_ios_new_rounded,
                  size: compact ? 16 : 18,
                  color: theme.textPrimary,
                ),
              ),
            ),
            SizedBox(width: compact ? 6 : 10),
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
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Semantics(
                      button: true,
                      toggled: _orientationLock.isLocked,
                      label: _orientationLock.isLocked
                          ? '${_orientationLock.label}，点按解除方向锁'
                          : '自动旋转，点按锁定当前方向',
                      child: SpringPressable(
                        key: const Key('compare_orientation_lock_btn'),
                        onTap: () => unawaited(_toggleOrientationLock()),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: _buildPureSurface(
                          theme: theme,
                          borderRadius: 999,
                          fillColor: _orientationLock.isLocked
                              ? theme.pack.controlActiveBg
                              : theme.glassFillElevated,
                          padding: EdgeInsets.all(compact ? 6.5 : 7.5),
                          child: Icon(
                            _orientationLock.isLocked
                                ? Icons.screen_lock_rotation_rounded
                                : Icons.screen_rotation_rounded,
                            size: 14,
                            color: _orientationLock.isLocked
                                ? theme.pack.controlActiveFg
                                : theme.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    SizedBox(width: compact ? 5 : 7),
                    SpringPressable(
                      key: const Key('compare_layout_toggle_btn'),
                      onTap: _toggleLayout,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: _buildPureSurface(
                        theme: theme,
                        borderRadius: 999,
                        fillColor: theme.glassFillElevated,
                        padding: EdgeInsets.symmetric(
                          horizontal: compact ? 8 : 11,
                          vertical: compact ? 6 : 7,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              effectiveTopBottom
                                  ? Icons.splitscreen_rounded
                                  : Icons.view_column_rounded,
                              size: 14,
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
                    SizedBox(width: compact ? 5 : 7),
                    SpringPressable(
                      key: const Key('compare_sync_toggle_btn'),
                      onTap: _toggleSyncZoom,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: _buildPureSurface(
                        theme: theme,
                        borderRadius: 999,
                        fillColor: _syncZoom
                            ? theme.pack.controlActiveBg
                            : theme.glassFillElevated,
                        padding: EdgeInsets.symmetric(
                          horizontal: compact ? 8 : 11,
                          vertical: compact ? 6 : 7,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              _syncZoom
                                  ? Icons.link_rounded
                                  : Icons.link_off_rounded,
                              size: 14,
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
                  ],
                ),
              ),
            ),
          ],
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

    return RepaintBoundary(
      child: OpticalSurfaceCard(
        theme: theme,
        color: theme.pack.cardSurface,
        borderRadius: paneRadius,
        borderColor: theme.pack.cardBorder,
        borderWidth: 0.9,
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            GestureDetector(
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
            // 右上角清晰元信息徽标（日期、分辨率/EXIF、体积）
            Positioned(
              top: compact ? 6 : 10,
              left: compact ? 6 : 10,
              right: compact ? 6 : 10,
              child: MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.15,
                child: IgnorePointer(
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: <Widget>[
                      Flexible(
                        child: _buildPureSurface(
                          theme: theme,
                          borderRadius: 999,
                          fillColor: theme.glassFillElevated.withValues(
                            alpha: 0.94,
                          ),
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 7 : 9,
                            vertical: compact ? 3.5 : 4.5,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.accent.withValues(alpha: 0.18),
                                ),
                                child: Text(
                                  label,
                                  style: ThemeTypography.numeralStyle(
                                    fontSize: compact ? 10 : 10.5,
                                    color: theme.accent,
                                  ),
                                ),
                              ),
                              if (metaText.isNotEmpty) ...<Widget>[
                                const SizedBox(width: 5),
                                Flexible(
                                  child: Text(
                                    metaText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      fontSize: compact ? 10 : 11,
                                      color: theme.textPrimary,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // 底部淘汰此图按钮
            Positioned(
              left: compact ? 6 : 10,
              right: compact ? 6 : 10,
              bottom: compact ? 6 : 10,
              child: MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.15,
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: SpringPressable(
                      key: eliminateKey,
                      onTap: () => unawaited(_handleEliminate(photo)),
                      borderRadius: 999,
                      rippleColor: theme.dangerColor,
                      child: _buildPureSurface(
                        theme: theme,
                        borderRadius: 999,
                        fillColor: theme.glassFillElevated.withValues(
                          alpha: 0.96,
                        ),
                        padding: EdgeInsets.symmetric(
                          horizontal: compact ? 11 : 14,
                          vertical: compact ? 6.5 : 8,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.delete_outline_rounded,
                              size: compact ? 14 : 15,
                              color: theme.dangerColor,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '淘汰此图',
                              maxLines: 1,
                              style: ThemeTypography.metaStyle(
                                fontSize: compact ? 11.5 : 12.5,
                                color: theme.dangerColor,
                                fontWeight: FontWeight.w600,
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
