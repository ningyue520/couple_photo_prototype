import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/collage_template_model.dart';
import '../services/album_library_store.dart';
import '../services/haptics_service.dart';
import '../services/media_import_service.dart';
import '../services/overlay_camera_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/album_action_sheets.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';

/// 拼图分格内的交互变换状态（双指自由缩放平移 + 居中磁吸计算，纯模型可单测）。
@immutable
class CollageSlotTransform {
  const CollageSlotTransform({
    this.scale = 1.0,
    this.offset = Offset.zero,
  });

  static const CollageSlotTransform identity = CollageSlotTransform();
  static const double minScale = 1.0;
  static const double maxScale = 3.0;
  static const double defaultSnapThreshold = 5.0;

  final double scale;
  final Offset offset;

  bool get isIdentity =>
      (scale - 1.0).abs() < 0.005 &&
      offset.dx.abs() < 0.5 &&
      offset.dy.abs() < 0.5;

  /// 计算磁吸居中吸附结果：当平移偏移落入中心 `±threshold` 区间时自动吸附至 `0.0` 并返回辅助线状态。
  static ({Offset offset, bool snappedX, bool snappedY}) applyMagneticSnap(
    Offset raw, {
    double maxOffset = 90.0,
    double threshold = defaultSnapThreshold,
  }) {
    final double clampedX = raw.dx.clamp(-maxOffset, maxOffset);
    final double clampedY = raw.dy.clamp(-maxOffset, maxOffset);
    final bool snapX = clampedX.abs() <= threshold;
    final bool snapY = clampedY.abs() <= threshold;
    return (
      offset: Offset(snapX ? 0.0 : clampedX, snapY ? 0.0 : clampedY),
      snappedX: snapX,
      snappedY: snapY,
    );
  }

  CollageSlotTransform copyWith({
    double? scale,
    Offset? offset,
  }) {
    return CollageSlotTransform(
      scale: (scale ?? this.scale).clamp(minScale, maxScale),
      offset: offset ?? this.offset,
    );
  }
}

/// 打开 V8.0-M2「高定出片排版工坊」独立二级页。
Future<void> openEditorialCollageStudioPage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  List<LibraryPhotoEntry> initialEntries = const <LibraryPhotoEntry>[],
  CollageTemplateKind? initialTemplate,
  OverlayCameraService? cameraService,
  MediaImportService? mediaService,
}) {
  return Navigator.of(context).push<void>(
    GalleryPageRoute<void>(
      builder: (_) => EditorialCollageStudioPage(
        theme: theme,
        libraryStore: libraryStore,
        initialEntries: initialEntries,
        initialTemplate: initialTemplate,
        cameraService: cameraService,
        mediaService: mediaService,
      ),
    ),
  );
}

/// V8.0-M2 高定出片排版工坊：
/// - 4 套阳光桌面纯色招牌模板（极简杂志双/三联刊、35mm 胶片故事长卷、桌面拍立得拼贴、已有旧照同框合成）
/// - 全模板消费 5 套 [GalleryThemePack] 极净纯色底色，支持一键换底色、编辑标题/日期地点水印/短句
/// - 内置公开相册选图器（严格仅读取公开活跃相册，绝不露出暗室或回收站照片）
/// - 高清渲染落盘 `cacheDir/shared_postcards/` 走 `saveFileToGallery` / `shareFile` 文件路径导出，零大 ByteArray OOM
class EditorialCollageStudioPage extends StatefulWidget {
  const EditorialCollageStudioPage({
    super.key,
    required this.theme,
    required this.libraryStore,
    this.initialEntries = const <LibraryPhotoEntry>[],
    this.initialTemplate,
    this.cameraService,
    this.mediaService,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final List<LibraryPhotoEntry> initialEntries;
  final CollageTemplateKind? initialTemplate;
  final OverlayCameraService? cameraService;
  final MediaImportService? mediaService;

  @override
  State<EditorialCollageStudioPage> createState() =>
      _EditorialCollageStudioPageState();
}

class _EditorialCollageStudioPageState
    extends State<EditorialCollageStudioPage> {
  final GlobalKey _canvasBoundaryKey = GlobalKey();
  late List<LibraryPhotoEntry> _selectedEntries;
  late CollageStudioConfig _config;
  final Map<String, CollageSlotTransform> _slotTransforms =
      <String, CollageSlotTransform>{};
  bool _exporting = false;
  bool _remoteDraggingLeft = false;
  bool _remoteDraggingRight = false;
  bool _remoteSnapX = false;
  bool _remoteSnapY = false;

  CollageSlotTransform _transformForPhoto(String photoId) =>
      _slotTransforms[photoId] ?? CollageSlotTransform.identity;

  void _updateSlotTransform(String photoId, CollageSlotTransform next) {
    setState(() {
      if (next.isIdentity) {
        _slotTransforms.remove(photoId);
      } else {
        _slotTransforms[photoId] = next;
      }
    });
  }

  void _swapPhotoSlots(int fromIndex, int toIndex) {
    if (fromIndex == toIndex) return;
    if (fromIndex < 0 ||
        toIndex < 0 ||
        fromIndex >= _selectedEntries.length ||
        toIndex >= _selectedEntries.length) {
      return;
    }
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    setState(() {
      final tmp = _selectedEntries[fromIndex];
      _selectedEntries[fromIndex] = _selectedEntries[toIndex];
      _selectedEntries[toIndex] = tmp;
    });
  }

  OverlayCameraService get _cameraService =>
      widget.cameraService ?? OverlayCameraService.instance;
  MediaImportService get _mediaService =>
      widget.mediaService ?? MediaImportService.instance;

  @override
  void initState() {
    super.initState();
    _selectedEntries = widget.initialEntries.take(6).toList();
    final initialTemplate = widget.initialTemplate ??
        CollageTemplateKind.recommendedForCount(_selectedEntries.length);
    _config = CollageStudioConfig(
      template: initialTemplate,
      themeId: widget.theme.pack.id,
      title: _deriveDefaultTitle(_selectedEntries),
      metaLine: _deriveDefaultMetaLine(_selectedEntries),
      whisperNote: _deriveDefaultWhisper(_selectedEntries),
    );
  }

  String _deriveDefaultTitle(List<LibraryPhotoEntry> entries) {
    if (entries.isEmpty) return widget.libraryStore.coupleLabel;
    final albumTitle = entries.first.album.title.trim();
    return albumTitle.isNotEmpty ? albumTitle : widget.libraryStore.coupleLabel;
  }

  String _deriveDefaultMetaLine(List<LibraryPhotoEntry> entries) {
    if (entries.isEmpty) {
      final now = DateTime.now();
      return '${now.year}.${now.month.toString().padLeft(2, '0')}.${now.day.toString().padLeft(2, '0')}';
    }
    final first = entries.first.photo;
    final parts = <String>[];
    if (first.dateLabel.trim().isNotEmpty) {
      parts.add(first.dateLabel.trim());
    } else if (entries.first.album.date.trim().isNotEmpty) {
      parts.add(entries.first.album.date.trim());
    }
    if (first.location.trim().isNotEmpty) {
      parts.add(first.location.trim());
    }
    return parts.join(' · ');
  }

  String _deriveDefaultWhisper(List<LibraryPhotoEntry> entries) {
    for (final entry in entries) {
      final c = entry.photo.caption.trim();
      if (c.isNotEmpty) return c;
    }
    final sig = widget.libraryStore.coupleSignature.trim();
    if (sig.isNotEmpty) return sig;
    return '把此刻的光线，仔细装订成这一页';
  }

  AdaptivePhotoTheme get _canvasTheme => AdaptivePhotoTheme.fromGalleryTheme(
    themeId: _config.themeId,
    ambientTintEnabled: false,
  );

  List<LibraryPhotoEntry> get _effectivePhotosForTemplate {
    final maxCount = _config.template.maxPhotos;
    if (_selectedEntries.length <= maxCount) return _selectedEntries;
    return _selectedEntries.sublist(0, maxCount);
  }

  bool get _hasEnoughPhotos =>
      _selectedEntries.length >= _config.template.minPhotos;

  Future<void> _openPublicPhotoPicker() async {
    if (_exporting) return;
    V3HapticsBridge.trigger('light_tap');
    final allPublic = widget.libraryStore.allPhotoEntries();
    if (allPublic.isEmpty) {
      GlassToast.show(
        context,
        '公开相册还没有照片，先去首页导入几张吧',
        theme: _canvasTheme,
        icon: Icons.photo_library_outlined,
      );
      return;
    }

    final picked = await showGalleryModalSheet<List<LibraryPhotoEntry>>(
      context: context,
      theme: _canvasTheme,
      sheetKey: const Key('collage_public_photo_picker'),
      maxHeightFactor: 0.84,
      contentPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
      builder: (sheetCtx) => _PublicLibraryPhotoPickerSheet(
        theme: _canvasTheme,
        libraryStore: widget.libraryStore,
        initialSelected: _selectedEntries,
        minCount: 2,
        maxCount: 6,
      ),
    );
    if (!mounted || picked == null || picked.isEmpty) return;
    setState(() {
      _selectedEntries = picked.take(6).toList();
      if (!_config.template.supportsCount(_selectedEntries.length)) {
        _config = _config.copyWith(
          template: CollageTemplateKind.recommendedForCount(
            _selectedEntries.length,
          ),
        );
      }
      if (_config.title.trim().isEmpty ||
          _config.title == widget.libraryStore.coupleLabel) {
        _config = _config.copyWith(
          title: _deriveDefaultTitle(_selectedEntries),
          metaLine: _deriveDefaultMetaLine(_selectedEntries),
          whisperNote: _deriveDefaultWhisper(_selectedEntries),
        );
      }
    });
  }

  Future<void> _openTextWatermarkEditor() async {
    if (_exporting) return;
    V3HapticsBridge.trigger('light_tap');
    final updated = await showGalleryModalSheet<CollageStudioConfig>(
      context: context,
      theme: _canvasTheme,
      sheetKey: const Key('collage_text_editor_sheet'),
      maxHeightFactor: 0.86,
      contentPadding: const EdgeInsets.fromLTRB(18, 2, 18, 14),
      builder: (sheetCtx) {
        final editor = _CollageTextEditorSheet(
          theme: _canvasTheme,
          initialConfig: _config,
        );
        if (GalleryModalSheetScope.isDesktopModalOf(sheetCtx)) {
          return editor;
        }
        return KeyboardAwareSheetWrapper(
          theme: _canvasTheme,
          child: editor,
        );
      },
    );
    if (!mounted || updated == null) return;
    setState(() => _config = updated);
  }

  void _swapRemotePairOrder() {
    if (_selectedEntries.length < 2) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      final first = _selectedEntries[0];
      _selectedEntries[0] = _selectedEntries[1];
      _selectedEntries[1] = first;
    });
  }

  void _resetRemoteOffsets() {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _config = _config.copyWith(
        leftOffsetX: 0.0,
        leftOffsetY: 0.0,
        rightOffsetX: 0.0,
        rightOffsetY: 0.0,
      );
    });
  }

  Future<String?> _renderCanvasToTempPngFile() async {
    final boundary =
        _canvasBoundaryKey.currentContext?.findRenderObject()
            as RenderRepaintBoundary?;
    if (boundary == null) return null;
    if (boundary.debugNeedsPaint) {
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return null;
    }

    // 按画布实际尺寸动态限幅像素比（长边 <= 2400px），防止超长胶片卷导出 OOM
    final size = boundary.size;
    final maxSide = math.max(size.width, size.height).clamp(1.0, 4000.0);
    final double pixelRatio = (2400.0 / maxSide).clamp(1.5, 2.8);

    final ui.Image image = await boundary.toImage(pixelRatio: pixelRatio);
    Uint8List? bytes;
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      bytes = byteData?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
    if (bytes == null || bytes.isEmpty) return null;

    final dir = await MediaImportService.instance.resolveExportCacheDirectory();
    unawaited(_pruneStaleSharedExports(dir));
    final ts = DateTime.now().millisecondsSinceEpoch;
    final fileName = 'withyou_${_config.template.id}_$ts.png';
    final outFile = File('${dir.path}${Platform.pathSeparator}$fileName');
    await outFile.writeAsBytes(bytes, flush: true);
    return outFile.path;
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

  Future<void> _safeDeleteTempFile(String? path) async {
    if (path == null || path.trim().isEmpty) return;
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  bool get _canUseNativeRemoteCompose {
    if (_config.template != CollageTemplateKind.remoteOldPhotoComposite) {
      return false;
    }
    if (_selectedEntries.length < 2) return false;
    final left = _selectedEntries[0].photo;
    final right = _selectedEntries[1].photo;
    return left.isLocalFile &&
        right.isLocalFile &&
        _config.leftOffsetX.abs() < 0.01 &&
        _config.leftOffsetY.abs() < 0.01 &&
        _config.rightOffsetX.abs() < 0.01 &&
        _config.rightOffsetY.abs() < 0.01;
  }

  Future<void> _handleSaveCompositeToLibrary() async {
    if (_exporting) return;
    if (_selectedEntries.length < 2) {
      GlassToast.show(
        context,
        '请先选择 2 张已有旧照再合成同框',
        theme: _canvasTheme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }

    final leftEntry = _selectedEntries[0];
    final rightEntry = _selectedEntries[1];
    setState(() => _exporting = true);
    try {
      V3HapticsBridge.trigger('light_tap');
      final composeRes = await _cameraService.composeRemotePair(
        leftPath: leftEntry.photo.assetPath,
        rightPath: rightEntry.photo.assetPath,
        mode: _config.compositeMode.wireValue,
        featherWidthRatio: _config.featherWidthRatio,
        leftLabel: _config.showWatermark ? leftEntry.photo.dateLabel : null,
        rightLabel: _config.showWatermark ? rightEntry.photo.dateLabel : null,
        saveToLibrary: true,
      );
      if (!mounted) return;
      if (!composeRes.ok || composeRes.record == null) {
        GlassToast.show(
          context,
          '当前环境暂不支持原生合成入库，可点击「保存相册」或「分享给 TA」导出成品',
          theme: _canvasTheme,
          icon: Icons.info_outline_rounded,
          duration: const Duration(milliseconds: 2400),
        );
        return;
      }

      final targetAlbumId =
          widget.libraryStore.albumById(leftEntry.album.albumId) != null
          ? leftEntry.album.albumId
          : widget.libraryStore.albums.firstOrNull?.albumId;
      if (targetAlbumId == null) {
        GlassToast.show(
          context,
          '暂无可用目标相册，请先新建相册',
          theme: _canvasTheme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      final records = <ImportedPhotoRecord>[composeRes.record!];
      await widget.libraryStore.addPhotosToAlbum(targetAlbumId, records);
      if (!mounted) return;
      final saved = await saveImportedPhotos(
        context,
        widget.libraryStore,
        records,
        theme: _canvasTheme,
      );
      if (saved && mounted) {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          '旧照同框新图已存入相册',
          theme: _canvasTheme,
          icon: Icons.check_circle_outline_rounded,
        );
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '合成存入相册失败，请稍后重试',
          theme: _canvasTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _handleExportFile({required bool share}) async {
    if (_exporting) return;
    if (!_hasEnoughPhotos) {
      GlassToast.show(
        context,
        '当前模板需要至少 ${_config.template.minPhotos} 张照片，请先点右上角选图',
        theme: _canvasTheme,
        icon: Icons.photo_library_outlined,
      );
      return;
    }

    setState(() => _exporting = true);
    String? tempPath;
    bool ownsTempFile = false;
    try {
      V3HapticsBridge.trigger('light_tap');
      if (_canUseNativeRemoteCompose) {
        final leftEntry = _selectedEntries[0];
        final rightEntry = _selectedEntries[1];
        final nativeRes = await _cameraService.composeRemotePair(
          leftPath: leftEntry.photo.assetPath,
          rightPath: rightEntry.photo.assetPath,
          mode: _config.compositeMode.wireValue,
          featherWidthRatio: _config.featherWidthRatio,
          leftLabel: _config.showWatermark ? leftEntry.photo.dateLabel : null,
          rightLabel: _config.showWatermark ? rightEntry.photo.dateLabel : null,
          saveToLibrary: false,
        );
        if (nativeRes.ok &&
            nativeRes.filePath != null &&
            nativeRes.filePath!.trim().isNotEmpty) {
          tempPath = nativeRes.filePath!.trim();
          ownsTempFile = true;
        }
      }

      if (tempPath == null) {
        tempPath = await _renderCanvasToTempPngFile();
        ownsTempFile = tempPath != null;
      }

      if (!mounted) return;
      if (tempPath == null || tempPath.isEmpty) {
        GlassToast.show(
          context,
          '生成高清排片失败，请重试',
          theme: _canvasTheme,
          icon: Icons.error_outline_rounded,
        );
        return;
      }

      final fileName =
          'withyou_${_config.template.id}_${DateTime.now().millisecondsSinceEpoch}.png';
      final result = share
          ? await _mediaService.shareFile(
              tempPath,
              mimeType: 'image/png',
              fileName: fileName,
              text: _config.title.trim().isNotEmpty
                  ? '与你同框 · ${_config.title.trim()}'
                  : '与你同框 · 高定出片',
            )
          : await _mediaService.saveFileToGallery(
              tempPath,
              displayName: fileName,
              mimeType: 'image/png',
            );

      if (!mounted) return;
      if (result.ok) {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          share
              ? '已调起系统分享'
              : '已保存高清成品至 ${result.label ?? '系统相册'}',
          theme: _canvasTheme,
          icon: Icons.check_circle_outline_rounded,
        );
      } else {
        GlassToast.show(
          context,
          share ? '未能打开分享面板，请稍后重试' : '未能保存到系统相册，请检查存储权限',
          theme: _canvasTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          share ? '分享过程异常，请重试' : '保存成品异常，请重试',
          theme: _canvasTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      // 保存相册已同步写入 MediaStore，可立即清理临时文件；系统分享需保留文件供第三方 App 读取，10 分钟后自动清理
      if (ownsTempFile && !share) {
        unawaited(_safeDeleteTempFile(tempPath));
      }
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = _canvasTheme;
    final windowSpec = AppWindowSpec.of(context);
    final screenSize = MediaQuery.sizeOf(context);
    final screenWidth = screenSize.width;
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final bool isTabletLandscape = windowSpec.useLeftNavRail;
    final bool useSplit = windowSpec.useCompactSplit || isTabletLandscape;
    final bool isTabletPortrait =
        windowSpec.isTabletDevice && !isTabletLandscape;
    final bool isCompactHeight = windowSpec.isCompactHeight;
    final compact = screenWidth <= 345;
    final double hPad = useSplit
        ? windowSpec.horizontalPadding
        : (compact ? 14.0 : windowSpec.horizontalPadding);
    final activePhotos = _effectivePhotosForTemplate;
    final Color stageBackdrop = theme.surfaceSecondary.withValues(
      alpha: theme.isLight ? 0.56 : 0.42,
    );

    Widget wrapExportableCanvas(Widget canvasBody) {
      final Color outerFill =
          _config.template == CollageTemplateKind.polaroidDesk
          ? theme.canvasBase
          : theme.paperFrameBg;
      // 展示阴影、圆角与光学微光放在 RepaintBoundary 外层，导出 PNG 保持纯净实底直角不留透明缺角
      return OpticalSurfaceCard(
        theme: theme,
        color: outerFill,
        borderRadius: 18,
        padding: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: RepaintBoundary(
          key: _canvasBoundaryKey,
          child: canvasBody,
        ),
      );
    }

    Widget buildCanvasStage({required double maxCanvasWidth}) {
      return Padding(
        padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 10),
        child: Container(
          key: const Key('collage_canvas_stage'),
          decoration: BoxDecoration(
            color: stageBackdrop,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(
              color: theme.cardBorderColor.withValues(alpha: 0.65),
              width: theme.cardBorderWidth,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: SingleChildScrollView(
            key: const PageStorageKey<String>('collage_canvas_scroll'),
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxCanvasWidth),
                child: _hasEnoughPhotos
                    ? wrapExportableCanvas(
                        _buildTemplateCanvas(
                          context,
                          theme: theme,
                          photos: activePhotos,
                        ),
                      )
                    : _buildNeedMorePhotosGuide(theme),
              ),
            ),
          ),
        ),
      );
    }

    Widget buildTemplateSelector({required bool wrapLayout}) {
      Widget chipFor(CollageTemplateKind tpl) {
        final active = _config.template == tpl;
        return Semantics(
          button: true,
          selected: active,
          label: tpl.label,
          child: SpringPressable(
            key: ValueKey<String>('collage_tpl_${tpl.id}'),
            onTap: () {
              V3HapticsBridge.trigger('light_tap');
              setState(() {
                _config = _config.copyWith(template: tpl);
              });
            },
            borderRadius: 999,
            rippleColor: theme.accent,
            child: AnimatedContainer(
              duration: AppMotion.reduceMotionOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              constraints: const BoxConstraints(minHeight: 40),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: active
                    ? theme.controlActiveBg
                    : theme.surfaceSecondary.withValues(alpha: 0.72),
                border: Border.all(
                  color: active ? theme.controlActiveBg : theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Text(
                tpl.label,
                maxLines: 1,
                softWrap: false,
                style: ThemeTypography.metaStyle(
                  color: active ? theme.controlActiveFg : theme.textPrimary,
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          ),
        );
      }

      if (wrapLayout) {
        return MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.25,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: CollageTemplateKind.values
                .map(chipFor)
                .toList(growable: false),
          ),
        );
      }
      return MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.25,
        child: SingleChildScrollView(
          key: const PageStorageKey<String>('collage_template_chips_scroll'),
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          child: Row(
            children: <Widget>[
              for (int i = 0; i < CollageTemplateKind.values.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(width: 7),
                chipFor(CollageTemplateKind.values[i]),
              ],
            ],
          ),
        ),
      );
    }

    Widget buildThemeAndTextBar({bool showInlineNameTag = true}) {
      Widget buildThemeSwatch(GalleryThemeId id, {double hitSize = 44.0}) {
        final pack = GalleryThemePack.of(id);
        final selected = _config.themeId == id;
        return Semantics(
          button: true,
          selected: selected,
          label: '底色：${id.label}',
          child: GestureDetector(
            key: ValueKey<String>(
              'collage_theme_${id.storageValue}',
            ),
            behavior: HitTestBehavior.opaque,
            onTap: () {
              V3HapticsBridge.trigger('light_tap');
              setState(() {
                _config = _config.copyWith(themeId: id);
              });
            },
            child: SizedBox(
              width: hitSize,
              height: hitSize,
              child: Center(
                child: Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: pack.canvasBase,
                    border: Border.all(
                      color: selected ? theme.accent : theme.cardBorderColor,
                      width: selected ? 2.2 : 0.9,
                    ),
                  ),
                  child: selected
                      ? Center(
                          child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: pack.accent,
                            ),
                          ),
                        )
                      : null,
                ),
              ),
            ),
          ),
        );
      }

      final Widget editTextBtn = clampResponsiveTextScale(
        context: context,
        maxScale: 1.25,
        child: SpringPressable(
          key: const Key('collage_edit_text_btn'),
          onTap: _openTextWatermarkEditor,
          borderRadius: 999,
          rippleColor: theme.accent,
          child: Container(
            constraints: const BoxConstraints(minHeight: 34),
            padding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 6.5,
            ),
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
                Icon(
                  Icons.text_fields_rounded,
                  size: 13.5,
                  color: theme.accent,
                ),
                const SizedBox(width: 4),
                Text(
                  '标题与水印',
                  style: ThemeTypography.metaStyle(
                    color: theme.textPrimary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      if (!showInlineNameTag) {
        // 横屏/平板右控制栏：色块与「标题与水印」分两行展示，确保矮横屏 6 个主题色块 100% 完整可见不截隐
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Wrap(
              spacing: 2,
              runSpacing: 2,
              children: GalleryThemeId.values
                  .map((id) => buildThemeSwatch(id, hitSize: 40.0))
                  .toList(growable: false),
            ),
            const SizedBox(height: 6),
            Align(alignment: Alignment.centerLeft, child: editTextBtn),
          ],
        );
      }

      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: GalleryThemeId.values
                        .map((id) => buildThemeSwatch(id))
                        .toList(growable: false),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              editTextBtn,
            ],
          ),
          const SizedBox(height: 2),
          Row(
            children: <Widget>[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 2.5,
                ),
                decoration: BoxDecoration(
                  color: theme.surfaceSecondary.withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '当前相纸 · ${_config.themeId.label}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ],
      );
    }

    Widget buildExportActionsBar({required bool stackedForRail}) {
      final bool isRemoteTpl =
          _config.template == CollageTemplateKind.remoteOldPhotoComposite;
      final Widget saveGalleryBtn = _ExportActionButton(
        buttonKey: const Key('collage_save_gallery_btn'),
        label: _exporting ? '导出中…' : '保存相册',
        icon: Icons.download_rounded,
        primary: true,
        disabled: _exporting || !_hasEnoughPhotos,
        theme: theme,
        onTap: () => _handleExportFile(share: false),
      );
      final Widget shareBtn = _ExportActionButton(
        buttonKey: const Key('collage_share_btn'),
        label: '分享给 TA',
        icon: Icons.ios_share_rounded,
        primary: false,
        disabled: _exporting || !_hasEnoughPhotos,
        theme: theme,
        onTap: () => _handleExportFile(share: true),
      );
      final Widget saveToLibraryBtn = _ExportActionButton(
        buttonKey: const Key('collage_save_to_library_btn'),
        label: _exporting ? '处理中…' : '存入相册',
        icon: Icons.photo_album_outlined,
        primary: false,
        disabled: _exporting || !_hasEnoughPhotos,
        theme: theme,
        onTap: _handleSaveCompositeToLibrary,
      );

      return MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.2,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final bool useTwoRows =
                isRemoteTpl && (stackedForRail || constraints.maxWidth < 360.0);
            if (useTwoRows) {
              // 主按钮独占一行 + 双次按钮并排一行，防止 340dp/300dp 侧栏或窄屏挤爆截断
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  saveGalleryBtn,
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      Expanded(child: saveToLibraryBtn),
                      const SizedBox(width: 8),
                      Expanded(child: shareBtn),
                    ],
                  ),
                ],
              );
            }
            return Row(
              children: <Widget>[
                if (isRemoteTpl) ...<Widget>[
                  Expanded(child: saveToLibraryBtn),
                  const SizedBox(width: 8),
                ],
                Expanded(child: saveGalleryBtn),
                const SizedBox(width: 8),
                Expanded(child: shareBtn),
              ],
            );
          },
        ),
      );
    }

    final double railWidth = isTabletLandscape
        ? 340.0
        : math.min(300.0, windowSpec.width * 0.42);
    final double splitBottomPad = safeBottom > 0 ? safeBottom + 10 : 14;

    Widget buildSplitControlScrollContent({required bool includeExportsInside}) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '版式与模板',
            style: ThemeTypography.metaStyle(
              color: theme.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          buildTemplateSelector(wrapLayout: true),
          if (_config.template ==
              CollageTemplateKind.remoteOldPhotoComposite) ...<Widget>[
            const SizedBox(height: 12),
            Text(
              '画面融合参数',
              style: ThemeTypography.metaStyle(
                color: theme.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            _buildRemoteCompositeControls(theme, compact || isCompactHeight),
          ],
          const SizedBox(height: 14),
          Row(
            children: <Widget>[
              Text(
                '相纸底色与文字',
                style: ThemeTypography.metaStyle(
                  color: theme.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: theme.surfaceSecondary,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  _config.themeId.label,
                  style: ThemeTypography.metaStyle(
                    color: theme.accent,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          buildThemeAndTextBar(showInlineNameTag: false),
          if (includeExportsInside) ...<Widget>[
            const SizedBox(height: 14),
            Divider(height: 0.6, thickness: 0.6, color: theme.dividerColor),
            const SizedBox(height: 12),
            buildExportActionsBar(stackedForRail: true),
          ],
        ],
      );
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: theme.statusBarIconBrightness,
        statusBarBrightness:
            theme.isLight ? Brightness.light : Brightness.dark,
        systemNavigationBarColor: theme.canvasBase,
        systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
      ),
      child: Scaffold(
        key: const Key('editorial_collage_studio_page'),
        backgroundColor: theme.canvasBase,
        body: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // 顶部极净导航栏（统一 AppResponsiveStage 对齐左右版心与超宽屏限宽）
              AppResponsiveStage(
                spec: windowSpec,
                horizontalPadding: hPad,
                topPadding: isCompactHeight ? 2 : 8,
                bottomPadding: isCompactHeight ? 2 : 6,
                child: clampResponsiveTextScale(
                  context: context,
                  maxScale: 1.25,
                  child: Row(
                    children: <Widget>[
                      GalleryBackButton(
                        key: const Key('collage_back_btn'),
                        theme: theme,
                        onTap: () {
                          if (ModalRoute.of(context)?.isCurrent == true) {
                            Navigator.of(context).pop();
                          }
                        },
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(
                              '高定出片工坊',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.titleStyle(
                                color: theme.textPrimary,
                                fontSize: isCompactHeight
                                    ? 16.5
                                    : (compact ? 17.5 : 19.0),
                                letterSpacing:
                                    theme.pack.titleLetterSpacing * 0.5,
                              ),
                            ),
                            Text(
                              '${_config.template.label} · 已选 ${_selectedEntries.length} 张',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: 11.2,
                              ).copyWith(
                                fontFeatures: ThemeTypography.tabularFigures,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      SpringPressable(
                        key: const Key('collage_pick_photos_btn'),
                        onTap: _openPublicPhotoPicker,
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 34),
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 10 : 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.cardSurfaceBg,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.photo_library_outlined,
                                size: 14.5,
                                color: theme.accent,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                _selectedEntries.isEmpty ? '选照片' : '换图',
                                style: ThemeTypography.metaStyle(
                                  color: theme.textPrimary,
                                  fontSize: 12,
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

              if (useSplit)
                Expanded(
                  child: AppResponsiveStage(
                    spec: windowSpec,
                    horizontalPadding: hPad,
                    topPadding: 12,
                    bottomPadding: splitBottomPad,
                    child: Row(
                      key: const Key('collage_tablet_landscape_split'),
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Expanded(
                          flex: 62,
                          child: Container(
                            key: const Key('split_left_pane_top'),
                            decoration: BoxDecoration(
                              color: stageBackdrop,
                              borderRadius: BorderRadius.circular(22),
                              border: Border.all(
                                color: theme.cardBorderColor.withValues(
                                  alpha: 0.65,
                                ),
                                width: theme.cardBorderWidth,
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: SizedBox.expand(
                              key: const Key('collage_canvas_stage'),
                              child: LayoutBuilder(
                                builder: (context, constraints) {
                                  final double availW = math.max(
                                    0.0,
                                    constraints.maxWidth,
                                  );
                                  final double availH = math.max(
                                    0.0,
                                    constraints.maxHeight,
                                  );
                                  final double maxCanvasH = math.max(
                                    0.0,
                                    availH - 24.0,
                                  );
                                  final double maxCanvasW = math.max(
                                    0.0,
                                    availW - 24.0,
                                  );
                                  if (!_hasEnoughPhotos) {
                                    return Center(
                                      child: SingleChildScrollView(
                                        physics: const BouncingScrollPhysics(),
                                        padding: const EdgeInsets.all(16),
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            maxWidth: 420.0,
                                          ),
                                          child: _buildNeedMorePhotosGuide(
                                            theme,
                                          ),
                                        ),
                                      ),
                                    );
                                  }
                                  final double designCanvasW = math.min(
                                    560.0,
                                    math.max(280.0, maxCanvasW),
                                  );
                                  return SingleChildScrollView(
                                    key: const PageStorageKey<String>(
                                      'collage_canvas_scroll',
                                    ),
                                    physics: const BouncingScrollPhysics(
                                      parent: AlwaysScrollableScrollPhysics(),
                                    ),
                                    padding: const EdgeInsets.all(14),
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        minHeight: math.max(
                                          0.0,
                                          maxCanvasH - 4.0,
                                        ),
                                      ),
                                      child: Center(
                                        child: ConstrainedBox(
                                          key: const Key(
                                            'collage_tablet_canvas_height_guard',
                                          ),
                                          constraints: BoxConstraints(
                                            maxWidth: designCanvasW,
                                          ),
                                          child: wrapExportableCanvas(
                                            _buildTemplateCanvas(
                                              context,
                                              theme: theme,
                                              photos: activePhotos,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        SizedBox(
                          key: const Key('split_right_pane_top'),
                          width: railWidth,
                          child: OpticalSurfaceCard(
                            key: const Key('collage_tablet_control_rail'),
                            theme: theme,
                            color: theme.paperFrameBg,
                            borderRadius: 22,
                            elevation: 0.9,
                            clipBehavior: Clip.antiAlias,
                            child: isCompactHeight
                                ? SingleChildScrollView(
                                    key: const PageStorageKey<String>(
                                      'collage_rail_scroll',
                                    ),
                                    physics: const BouncingScrollPhysics(
                                      parent: AlwaysScrollableScrollPhysics(),
                                    ),
                                    padding: const EdgeInsets.all(14),
                                    child: buildSplitControlScrollContent(
                                      includeExportsInside: true,
                                    ),
                                  )
                                : Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: <Widget>[
                                      Expanded(
                                        child: SingleChildScrollView(
                                          key: const PageStorageKey<String>(
                                            'collage_rail_scroll',
                                          ),
                                          physics: const BouncingScrollPhysics(
                                            parent:
                                                AlwaysScrollableScrollPhysics(),
                                          ),
                                          padding: const EdgeInsets.all(16),
                                          child: buildSplitControlScrollContent(
                                            includeExportsInside: false,
                                          ),
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.fromLTRB(
                                          16,
                                          12,
                                          16,
                                          14,
                                        ),
                                        decoration: BoxDecoration(
                                          border: Border(
                                            top: BorderSide(
                                              color: theme.dividerColor,
                                              width: 0.6,
                                            ),
                                          ),
                                        ),
                                        child: buildExportActionsBar(
                                          stackedForRail: true,
                                        ),
                                      ),
                                    ],
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else ...<Widget>[
                // 中央可滚动出片画布预览区（平板竖屏统一版心，手机竖屏原样）
                Expanded(
                  child: AppResponsiveStage(
                    spec: windowSpec,
                    horizontalPadding: 0,
                    child: buildCanvasStage(
                      maxCanvasWidth: isTabletPortrait ? 520.0 : 440.0,
                    ),
                  ),
                ),

                // 底部极净控制面板（限高 <= 0.44 屏高 + 可滚动，防止 320x568 羽化模式压死画布）
                Container(
                  padding: EdgeInsets.fromLTRB(
                    hPad,
                    11,
                    hPad,
                    safeBottom > 0 ? safeBottom + 8 : 12,
                  ),
                  decoration: BoxDecoration(
                    color: theme.paperFrameBg,
                    border: Border(
                      top: BorderSide(
                        color: theme.cardBorderColor,
                        width: theme.cardBorderWidth,
                      ),
                    ),
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: isTabletPortrait
                            ? math.min(windowSpec.contentMaxWidth, 680.0)
                            : double.infinity,
                        maxHeight: math.max(168.0, screenSize.height * 0.44),
                      ),
                      child: SingleChildScrollView(
                        physics: const BouncingScrollPhysics(),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            buildTemplateSelector(wrapLayout: false),
                            const SizedBox(height: 10),
                            if (_config.template ==
                                CollageTemplateKind
                                    .remoteOldPhotoComposite) ...<Widget>[
                              _buildRemoteCompositeControls(theme, compact),
                              const SizedBox(height: 9),
                            ],
                            buildThemeAndTextBar(showInlineNameTag: true),
                            const SizedBox(height: 10),
                            buildExportActionsBar(stackedForRail: false),
                          ],
                        ),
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

  Widget _buildNeedMorePhotosGuide(AdaptivePhotoTheme theme) {
    final needed = _config.template.minPhotos;
    return OpticalSurfaceCard(
      key: const Key('collage_empty_guide'),
      theme: theme,
      color: theme.paperFrameBg,
      borderRadius: theme.cardRadius,
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: theme.accent.withValues(
                alpha: theme.isLight ? 0.12 : 0.22,
              ),
            ),
            child: Icon(
              Icons.auto_awesome_mosaic_outlined,
              size: 24,
              color: theme.accent,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '「${_config.template.label}」需要至少 $needed 张照片',
            textAlign: TextAlign.center,
            style: ThemeTypography.sectionHeadingStyle(
              color: theme.textPrimary,
              fontSize: 15.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _config.template.subtitle,
            textAlign: TextAlign.center,
            style: ThemeTypography.metaStyle(
              color: theme.textSecondary,
              fontSize: 12.2,
            ),
          ),
          const SizedBox(height: 16),
          SpringPressable(
            key: const Key('collage_guide_pick_btn'),
            onTap: _openPublicPhotoPicker,
            borderRadius: 999,
            rippleColor: theme.accent,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: theme.controlActiveBg,
              ),
              child: Text(
                '从公开相册挑 $needed–${_config.template.maxPhotos} 张照片',
                style: ThemeTypography.bodyStyle(
                  color: theme.controlActiveFg,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRemoteCompositeControls(AdaptivePhotoTheme theme, bool compact) {
    final isFeather =
        _config.compositeMode == RemoteCompositeMode.featherBlend;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    for (final mode in RemoteCompositeMode.values) ...<Widget>[
                      SpringPressable(
                        key: ValueKey<String>(
                          'collage_remote_mode_${mode.wireValue}',
                        ),
                        onTap: () {
                          V3HapticsBridge.trigger('light_tap');
                          setState(() {
                            _config = _config.copyWith(compositeMode: mode);
                          });
                        },
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 9 : 11,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: _config.compositeMode == mode
                                ? theme.accent.withValues(
                                    alpha: theme.isLight ? 0.14 : 0.24,
                                  )
                                : theme.surfaceSecondary,
                            border: Border.all(
                              color: _config.compositeMode == mode
                                  ? theme.accent.withValues(alpha: 0.5)
                                  : theme.cardBorderColor,
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Text(
                            mode.label,
                            style: ThemeTypography.metaStyle(
                              color: _config.compositeMode == mode
                                  ? theme.accent
                                  : theme.textSecondary,
                              fontSize: 11.4,
                              fontWeight: _config.compositeMode == mode
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                  ],
                ),
              ),
            ),
            SpringPressable(
              key: const Key('collage_remote_swap_btn'),
              onTap: _swapRemotePairOrder,
              borderRadius: 999,
              rippleColor: theme.accent,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: theme.surfaceSecondary,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      Icons.swap_horiz_rounded,
                      size: 14,
                      color: theme.textPrimary,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      '互换',
                      style: ThemeTypography.metaStyle(
                        color: theme.textPrimary,
                        fontSize: 11.2,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        if (isFeather)
          Row(
            children: <Widget>[
              Text(
                '柔光羽化',
                style: ThemeTypography.metaStyle(
                  color: theme.textSecondary,
                  fontSize: 11.2,
                ),
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderThemeData(
                    activeTrackColor: theme.accent,
                    inactiveTrackColor: theme.dividerColor,
                    thumbColor: theme.accent,
                    trackHeight: 2.2,
                  ),
                  child: Slider(
                    key: const Key('collage_feather_slider'),
                    value: _config.featherWidthRatio.clamp(0.08, 0.36),
                    min: 0.08,
                    max: 0.36,
                    onChanged: (v) {
                      setState(() {
                        _config = _config.copyWith(featherWidthRatio: v);
                      });
                    },
                  ),
                ),
              ),
              if (_config.leftOffsetX.abs() > 0.01 ||
                  _config.rightOffsetX.abs() > 0.01 ||
                  _config.leftOffsetY.abs() > 0.01 ||
                  _config.rightOffsetY.abs() > 0.01)
                GestureDetector(
                  onTap: _resetRemoteOffsets,
                  child: Text(
                    '重置对齐',
                    style: ThemeTypography.metaStyle(
                      color: theme.accent,
                      fontSize: 11.2,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
            ],
          ),
      ],
    );
  }

  Widget _buildTemplateCanvas(
    BuildContext context, {
    required AdaptivePhotoTheme theme,
    required List<LibraryPhotoEntry> photos,
  }) {
    switch (_config.template) {
      case CollageTemplateKind.editorialSpread:
        return _buildEditorialSpreadCanvas(context, theme, photos);
      case CollageTemplateKind.filmRoll35mm:
        return _buildFilmRollCanvas(context, theme, photos);
      case CollageTemplateKind.polaroidDesk:
        return _buildPolaroidDeskCanvas(context, theme, photos);
      case CollageTemplateKind.remoteOldPhotoComposite:
        return _buildRemoteCompositeCanvas(context, theme, photos);
    }
  }

  /// 模板 1：极简杂志双联 / 三联刊（纯实底画布，供外层展示卡与导出共享零缺角）
  Widget _buildEditorialSpreadCanvas(
    BuildContext context,
    AdaptivePhotoTheme theme,
    List<LibraryPhotoEntry> photos,
  ) {
    final screenSize = MediaQuery.sizeOf(context);
    final screenWidth = screenSize.width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final isTriad = photos.length >= 3;

    return Container(
      key: const Key('collage_canvas_editorial'),
      color: theme.paperFrameBg,
      padding: const EdgeInsets.fromLTRB(18, 22, 18, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (_config.showWatermark) ...<Widget>[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Flexible(
                  child: Text(
                    'WITH YOU · ISSUE',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.accent,
                      fontSize: 10,
                      letterSpacing: 1.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    _config.metaLine,
                    maxLines: 1,
                    textAlign: TextAlign.right,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 10.5,
                    ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _config.title.trim().isNotEmpty
                  ? _config.title.trim()
                  : widget.libraryStore.coupleLabel,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.albumTitleStyle.copyWith(
                fontSize: 22,
                height: 1.2,
                letterSpacing: theme.pack.titleLetterSpacing,
                color: theme.textPrimary,
              ),
            ),
            const SizedBox(height: 14),
          ],
          if (!isTriad)
            Row(
              children: <Widget>[
                Expanded(
                  child: AspectRatio(
                    aspectRatio: 0.78,
                    child: _buildCanvasImage(
                      photos[0].photo,
                      slotIndex: 0,
                      theme: theme,
                      screenWidth: screenWidth * 0.5,
                      dpr: dpr,
                      radius: 8,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: AspectRatio(
                    aspectRatio: 0.78,
                    child: _buildCanvasImage(
                      photos[1].photo,
                      slotIndex: 1,
                      theme: theme,
                      screenWidth: screenWidth * 0.5,
                      dpr: dpr,
                      radius: 8,
                    ),
                  ),
                ),
              ],
            )
          else ...<Widget>[
            AspectRatio(
              aspectRatio: 1.48,
              child: _buildCanvasImage(
                photos[0].photo,
                slotIndex: 0,
                theme: theme,
                screenWidth: screenWidth,
                dpr: dpr,
                radius: 8,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: AspectRatio(
                    aspectRatio: 1.0,
                    child: _buildCanvasImage(
                      photos[1].photo,
                      slotIndex: 1,
                      theme: theme,
                      screenWidth: screenWidth * 0.5,
                      dpr: dpr,
                      radius: 8,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: AspectRatio(
                    aspectRatio: 1.0,
                    child: _buildCanvasImage(
                      photos[2].photo,
                      slotIndex: 2,
                      theme: theme,
                      screenWidth: screenWidth * 0.5,
                      dpr: dpr,
                      radius: 8,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (_config.showWatermark &&
              _config.whisperNote.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 14),
            Divider(height: 1, color: theme.dividerColor),
            const SizedBox(height: 10),
            Text(
              _config.whisperNote.trim(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.bodyStyle(
                color: theme.textSecondary,
                fontSize: 12.2,
                height: 1.45,
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 模板 2：35mm 胶片故事长卷（3–6 张）
  Widget _buildFilmRollCanvas(
    BuildContext context,
    AdaptivePhotoTheme theme,
    List<LibraryPhotoEntry> photos,
  ) {
    final screenSize = MediaQuery.sizeOf(context);
    final screenWidth = screenSize.width;
    final dpr = MediaQuery.devicePixelRatioOf(context);

    return Container(
      key: const Key('collage_canvas_film_roll'),
      color: theme.paperFrameBg,
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (_config.showWatermark) ...<Widget>[
            Row(
              children: <Widget>[
                Container(
                  width: 14,
                  height: 1.4,
                  color: theme.accent,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    _config.title.trim().isNotEmpty
                        ? _config.title.trim()
                        : '35mm 时光长卷',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${photos.length}F',
                  style: ThemeTypography.metaStyle(
                    color: theme.accent,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                ),
              ],
            ),
            if (_config.metaLine.trim().isNotEmpty) ...<Widget>[
              const SizedBox(height: 3),
              Text(
                _config.metaLine.trim(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: theme.textSecondary,
                  fontSize: 10.8,
                ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
              ),
            ],
            const SizedBox(height: 12),
          ],
          for (var i = 0; i < photos.length; i++) ...<Widget>[
            Container(
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                color: theme.canvasBase,
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  AspectRatio(
                    aspectRatio: 1.56,
                    child: _buildCanvasImage(
                      photos[i].photo,
                      slotIndex: i,
                      theme: theme,
                      screenWidth: screenWidth,
                      dpr: dpr,
                      radius: 6,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Row(
                    children: <Widget>[
                      Text(
                        (i + 1).toString().padLeft(2, '0'),
                        style: ThemeTypography.numeralStyle(
                          color: theme.accent,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          photos[i].photo.caption.trim().isNotEmpty
                              ? photos[i].photo.caption.trim()
                              : photos[i].photo.dateLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 10.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (i < photos.length - 1) const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  /// 模板 3：桌面拍立得拼贴（2–4 张）
  Widget _buildPolaroidDeskCanvas(
    BuildContext context,
    AdaptivePhotoTheme theme,
    List<LibraryPhotoEntry> photos,
  ) {
    final screenSize = MediaQuery.sizeOf(context);
    final screenWidth = screenSize.width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final angles = reduceMotion
        ? const <double>[0.0, 0.0, 0.0, 0.0]
        : const <double>[-0.032, 0.028, 0.024, -0.026];
    final shadowInk =
        theme.isLight ? const Color(0xFF2F2A26) : const Color(0xFF0E0D0C);

    Widget buildPolaroid(int idx) {
      final entry = photos[idx];
      final note = entry.photo.caption.trim().isNotEmpty
          ? entry.photo.caption.trim()
          : entry.photo.dateLabel;
      return Transform.rotate(
        angle: angles[idx % angles.length],
        child: Container(
          padding: const EdgeInsets.fromLTRB(7, 7, 7, 13),
          decoration: BoxDecoration(
            color: theme.isLight ? Colors.white : theme.cardSurfaceBg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: shadowInk.withValues(alpha: theme.isLight ? 0.08 : 0.30),
                blurRadius: 12,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              AspectRatio(
                aspectRatio: 0.96,
                child: _buildCanvasImage(
                  entry.photo,
                  slotIndex: idx,
                  theme: theme,
                  screenWidth: screenWidth * 0.5,
                  dpr: dpr,
                  radius: 5,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                note.isNotEmpty ? note : 'NO.0${idx + 1}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: theme.textSecondary,
                  fontSize: 10.2,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      key: const Key('collage_canvas_polaroid'),
      color: theme.canvasBase,
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (photos.length <= 2)
            Row(
              children: <Widget>[
                Expanded(child: buildPolaroid(0)),
                const SizedBox(width: 12),
                Expanded(child: buildPolaroid(1)),
              ],
            )
          else ...<Widget>[
            Row(
              children: <Widget>[
                Expanded(child: buildPolaroid(0)),
                const SizedBox(width: 12),
                Expanded(child: buildPolaroid(1)),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: <Widget>[
                Expanded(child: buildPolaroid(2)),
                const SizedBox(width: 12),
                if (photos.length >= 4)
                  Expanded(child: buildPolaroid(3))
                else
                  const Expanded(child: SizedBox.shrink()),
              ],
            ),
          ],
          if (_config.showWatermark) ...<Widget>[
            const SizedBox(height: 16),
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    _config.title.trim().isNotEmpty
                        ? _config.title.trim()
                        : widget.libraryStore.coupleLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    _config.metaLine,
                    maxLines: 1,
                    textAlign: TextAlign.right,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 10.8,
                    ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// 模板 4：已有旧照同框合成（左右无缝双拼 / 中心柔光羽化，支持拖动微调对齐）
  Widget _buildRemoteCompositeCanvas(
    BuildContext context,
    AdaptivePhotoTheme theme,
    List<LibraryPhotoEntry> photos,
  ) {
    final screenSize = MediaQuery.sizeOf(context);
    final screenWidth = screenSize.width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final left = photos[0];
    final right = photos[1];
    final isFeather =
        _config.compositeMode == RemoteCompositeMode.featherBlend;
    final featherHalf = (_config.featherWidthRatio * 0.5).clamp(0.04, 0.18);

    Widget buildPhotoPlane({
      required int slotIndex,
      required PhotoItem photo,
      required double offsetX,
      required double offsetY,
      required bool isLeft,
      required double scaleFactor,
    }) {
      final bool draggingThis =
          isLeft ? _remoteDraggingLeft : _remoteDraggingRight;
      return ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Transform.translate(
              offset: Offset(offsetX * scaleFactor, offsetY * scaleFactor),
              child: Image(
                image: PhotoImageProviders.stillForTier(
                  photo.assetPath,
                  tier: PhotoDecodeTier.fullHero,
                  logicalScreenWidth: screenWidth * 0.6,
                  devicePixelRatio: dpr,
                  isAnimated: photo.isAnimatedImage,
                  sha256: photo.sha256,
                ),
                fit: BoxFit.cover,
                alignment: photo.smartAlignment,
                width: double.infinity,
                height: double.infinity,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => ColoredBox(
                  color: theme.surfaceSecondary,
                ),
              ),
            ),
            if (!_exporting && draggingThis && _remoteSnapX)
              IgnorePointer(
                child: Center(
                  child: Container(
                    key: ValueKey<String>('collage_remote_snap_v_$slotIndex'),
                    width: 0.9,
                    color: theme.accent.withValues(alpha: 0.85),
                  ),
                ),
              ),
            if (!_exporting && draggingThis && _remoteSnapY)
              IgnorePointer(
                child: Center(
                  child: Container(
                    key: ValueKey<String>('collage_remote_snap_h_$slotIndex'),
                    height: 0.9,
                    color: theme.accent.withValues(alpha: 0.85),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    void handleRemotePanDelta({
      required bool isLeft,
      required Offset delta,
      required double scaleFactor,
    }) {
      final double curX = isLeft ? _config.leftOffsetX : _config.rightOffsetX;
      final double curY = isLeft ? _config.leftOffsetY : _config.rightOffsetY;
      final double safeFactor = scaleFactor > 0.2 ? scaleFactor : 1.0;
      final snapped = CollageSlotTransform.applyMagneticSnap(
        Offset(curX + delta.dx / safeFactor, curY + delta.dy / safeFactor),
        maxOffset: 60.0,
      );
      if ((snapped.snappedX && !_remoteSnapX) ||
          (snapped.snappedY && !_remoteSnapY)) {
        V3HapticsBridge.trigger('light_tap');
      }
      setState(() {
        _remoteSnapX = snapped.snappedX;
        _remoteSnapY = snapped.snappedY;
        _config = isLeft
            ? _config.copyWith(
                leftOffsetX: snapped.offset.dx,
                leftOffsetY: snapped.offset.dy,
              )
            : _config.copyWith(
                rightOffsetX: snapped.offset.dx,
                rightOffsetY: snapped.offset.dy,
              );
      });
    }

    void endRemoteDrag() {
      setState(() {
        _remoteDraggingLeft = false;
        _remoteDraggingRight = false;
        _remoteSnapX = false;
        _remoteSnapY = false;
      });
    }

    Widget buildDraggableHalf({
      required int slotIndex,
      required PhotoItem photo,
      required double offsetX,
      required double offsetY,
      required bool isLeft,
      required double scaleFactor,
    }) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (_) {
          setState(() {
            _remoteDraggingLeft = isLeft;
            _remoteDraggingRight = !isLeft;
          });
        },
        onPanUpdate: (details) => handleRemotePanDelta(
          isLeft: isLeft,
          delta: details.delta,
          scaleFactor: scaleFactor,
        ),
        onPanEnd: (_) => endRemoteDrag(),
        onPanCancel: endRemoteDrag,
        child: buildPhotoPlane(
          slotIndex: slotIndex,
          photo: photo,
          offsetX: offsetX,
          offsetY: offsetY,
          isLeft: isLeft,
          scaleFactor: scaleFactor,
        ),
      );
    }

    final List<String> pairDates = <String>[
      left.photo.dateLabel.trim(),
      right.photo.dateLabel.trim(),
    ].where((s) => s.isNotEmpty).toList(growable: false);
    final String pairDateText = pairDates.join('  ×  ');

    return Container(
      key: const Key('collage_canvas_remote_composite'),
      color: theme.paperFrameBg,
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: AspectRatio(
              aspectRatio: 1.08,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final double halfW = constraints.maxWidth * 0.5;
                  final double scaleFactor = (halfW / 180.0).clamp(0.45, 2.2);
                  if (isFeather) {
                    // 顶层单一手势分发：左半按住拖左图，右半按住拖右图，根治右图拦截手势导致左图拖不动的 Bug
                    return GestureDetector(
                      key: const Key('collage_feather_pan_surface'),
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (details) {
                        final bool hitLeft =
                            details.localPosition.dx < halfW;
                        setState(() {
                          _remoteDraggingLeft = hitLeft;
                          _remoteDraggingRight = !hitLeft;
                        });
                      },
                      onPanUpdate: (details) {
                        handleRemotePanDelta(
                          isLeft: _remoteDraggingLeft,
                          delta: details.delta,
                          scaleFactor: scaleFactor,
                        );
                      },
                      onPanEnd: (_) => endRemoteDrag(),
                      onPanCancel: endRemoteDrag,
                      child: Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          Positioned.fill(
                            child: buildPhotoPlane(
                              slotIndex: 0,
                              photo: left.photo,
                              offsetX: _config.leftOffsetX,
                              offsetY: _config.leftOffsetY,
                              isLeft: true,
                              scaleFactor: scaleFactor,
                            ),
                          ),
                          Positioned.fill(
                            child: ShaderMask(
                              blendMode: BlendMode.dstIn,
                              shaderCallback: (rect) {
                                return LinearGradient(
                                  begin: Alignment.centerLeft,
                                  end: Alignment.centerRight,
                                  stops: <double>[
                                    (0.5 - featherHalf).clamp(0.05, 0.48),
                                    (0.5 + featherHalf).clamp(0.52, 0.95),
                                  ],
                                  colors: const <Color>[
                                    Colors.transparent,
                                    Colors.white,
                                  ],
                                ).createShader(rect);
                              },
                              child: buildPhotoPlane(
                                slotIndex: 1,
                                photo: right.photo,
                                offsetX: _config.rightOffsetX,
                                offsetY: _config.rightOffsetY,
                                isLeft: false,
                                scaleFactor: scaleFactor,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  }
                  return Row(
                    children: <Widget>[
                      Expanded(
                        child: buildDraggableHalf(
                          slotIndex: 0,
                          photo: left.photo,
                          offsetX: _config.leftOffsetX,
                          offsetY: _config.leftOffsetY,
                          isLeft: true,
                          scaleFactor: scaleFactor,
                        ),
                      ),
                      Container(width: 1.5, color: theme.paperFrameBg),
                      Expanded(
                        child: buildDraggableHalf(
                          slotIndex: 1,
                          photo: right.photo,
                          offsetX: _config.rightOffsetX,
                          offsetY: _config.rightOffsetY,
                          isLeft: false,
                          scaleFactor: scaleFactor,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
          if (_config.showWatermark) ...<Widget>[
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    _config.title.trim().isNotEmpty
                        ? _config.title.trim()
                        : '跨越山海 · 此刻同框',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (pairDateText.isNotEmpty) ...<Widget>[
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      pairDateText,
                      maxLines: 1,
                      textAlign: TextAlign.right,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 10.5,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCanvasImage(
    PhotoItem photo, {
    required int slotIndex,
    required AdaptivePhotoTheme theme,
    required double screenWidth,
    required double dpr,
    required double radius,
  }) {
    return _InteractiveCollageSlot(
      key: ValueKey<String>('collage_slot_$slotIndex'),
      slotIndex: slotIndex,
      photo: photo,
      theme: theme,
      screenWidth: screenWidth,
      dpr: dpr,
      radius: radius,
      transform: _transformForPhoto(photo.id),
      exporting: _exporting,
      onTransformChanged: (next) => _updateSlotTransform(photo.id, next),
      onSwapWithSlot: (fromIndex) => _swapPhotoSlots(fromIndex, slotIndex),
    );
  }
}

/// V10.0 拼图互动分格：
/// - 初始默认以 AI 人脸锚点 `photo.smartAlignment` 构图防裁脸；
/// - 支持格内双指自由缩放平移（双击复位）、居中磁吸极细参考线；
/// - 支持长按分格拖放至另一分格互换位置。
class _InteractiveCollageSlot extends StatefulWidget {
  const _InteractiveCollageSlot({
    super.key,
    required this.slotIndex,
    required this.photo,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.radius,
    required this.transform,
    required this.exporting,
    required this.onTransformChanged,
    required this.onSwapWithSlot,
  });

  final int slotIndex;
  final PhotoItem photo;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final double radius;
  final CollageSlotTransform transform;
  final bool exporting;
  final ValueChanged<CollageSlotTransform> onTransformChanged;
  final ValueChanged<int> onSwapWithSlot;

  @override
  State<_InteractiveCollageSlot> createState() =>
      _InteractiveCollageSlotState();
}

class _InteractiveCollageSlotState extends State<_InteractiveCollageSlot> {
  double _startScale = 1.0;
  Offset _startOffset = Offset.zero;
  Offset _startFocal = Offset.zero;
  bool _isInteracting = false;
  bool _snappedX = false;
  bool _snappedY = false;

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final photo = widget.photo;
    final transform = widget.transform;

    final Widget imageWidget = Image(
      image: PhotoImageProviders.stillForTier(
        photo.assetPath,
        tier: PhotoDecodeTier.editorialCard,
        logicalScreenWidth: widget.screenWidth,
        devicePixelRatio: widget.dpr,
        isAnimated: photo.isAnimatedImage,
        sha256: photo.sha256,
      ),
      fit: BoxFit.cover,
      alignment: photo.smartAlignment,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => ColoredBox(
        color: theme.surfaceSecondary,
        child: Icon(
          Icons.photo_outlined,
          size: 24,
          color: theme.textSecondary,
        ),
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final double refSide = math
            .min(
              constraints.maxWidth.isFinite ? constraints.maxWidth : 240.0,
              constraints.maxHeight.isFinite ? constraints.maxHeight : 240.0,
            )
            .clamp(80.0, 600.0);
        final double scaleFactor = (refSide / 240.0).clamp(0.4, 2.5);

        final Widget transformedContent = ClipRRect(
          borderRadius: BorderRadius.circular(widget.radius),
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              Transform.translate(
                offset: Offset(
                  transform.offset.dx * scaleFactor,
                  transform.offset.dy * scaleFactor,
                ),
                child: Transform.scale(
                  scale: transform.scale,
                  child: imageWidget,
                ),
              ),
              if (!widget.exporting && _isInteracting && _snappedX)
                IgnorePointer(
                  child: Center(
                    child: Container(
                      key: ValueKey<String>(
                        'collage_snap_guide_v_${widget.slotIndex}',
                      ),
                      width: 0.9,
                      color: theme.accent.withValues(alpha: 0.9),
                    ),
                  ),
                ),
              if (!widget.exporting && _isInteracting && _snappedY)
                IgnorePointer(
                  child: Center(
                    child: Container(
                      key: ValueKey<String>(
                        'collage_snap_guide_h_${widget.slotIndex}',
                      ),
                      height: 0.9,
                      color: theme.accent.withValues(alpha: 0.9),
                    ),
                  ),
                ),
            ],
          ),
        );

        if (widget.exporting) {
          return transformedContent;
        }

        return DragTarget<int>(
          onWillAcceptWithDetails: (details) => details.data != widget.slotIndex,
          onAcceptWithDetails: (details) => widget.onSwapWithSlot(details.data),
          builder: (context, candidateData, rejectedData) {
            final bool isDropHovering = candidateData.isNotEmpty;
            return LongPressDraggable<int>(
              data: widget.slotIndex,
              delay: const Duration(milliseconds: 360),
              onDragStarted: () {
                V3HapticsBridge.trigger('light_tap');
              },
              feedback: Material(
                type: MaterialType.transparency,
                child: Opacity(
                  opacity: 0.88,
                  child: Container(
                    width: 96,
                    height: 96,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: theme.accent, width: 1.8),
                      boxShadow: theme.opticalCardShadows(elevation: 1.4),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: imageWidget,
                  ),
                ),
              ),
              childWhenDragging: Opacity(
                opacity: 0.42,
                child: transformedContent,
              ),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onDoubleTap: () {
                  if (!transform.isIdentity) {
                    V3HapticsBridge.trigger('light_tap');
                    widget.onTransformChanged(CollageSlotTransform.identity);
                  }
                },
                onScaleStart: (details) {
                  _startScale = transform.scale;
                  _startOffset = transform.offset;
                  _startFocal = details.localFocalPoint;
                  setState(() => _isInteracting = true);
                },
                onScaleUpdate: (details) {
                  final double nextScale = (_startScale * details.scale).clamp(
                    CollageSlotTransform.minScale,
                    CollageSlotTransform.maxScale,
                  );
                  final double maxPan = 48.0 + (nextScale - 1.0) * 60.0;
                  final Offset deltaNormalized =
                      (details.localFocalPoint - _startFocal) / scaleFactor;
                  final Offset rawOffset = _startOffset + deltaNormalized;
                  final snapped = CollageSlotTransform.applyMagneticSnap(
                    rawOffset,
                    maxOffset: maxPan,
                  );
                  if ((snapped.snappedX && !_snappedX) ||
                      (snapped.snappedY && !_snappedY)) {
                    V3HapticsBridge.trigger('light_tap');
                  }
                  setState(() {
                    _snappedX = snapped.snappedX;
                    _snappedY = snapped.snappedY;
                  });
                  widget.onTransformChanged(
                    CollageSlotTransform(
                      scale: nextScale,
                      offset: snapped.offset,
                    ),
                  );
                },
                onScaleEnd: (_) {
                  setState(() {
                    _isInteracting = false;
                    _snappedX = false;
                    _snappedY = false;
                  });
                },
                child: AnimatedContainer(
                  duration: AppMotion.reduceMotionOf(context)
                      ? Duration.zero
                      : AppMotion.quickSwitch,
                  curve: AppMotion.switchCurve,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(widget.radius),
                    border: isDropHovering
                        ? Border.all(color: theme.accent, width: 2.0)
                        : null,
                  ),
                  child: transformedContent,
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _ExportActionButton extends StatelessWidget {
  const _ExportActionButton({
    required this.buttonKey,
    required this.label,
    required this.icon,
    required this.primary,
    required this.disabled,
    required this.theme,
    required this.onTap,
  });

  final Key buttonKey;
  final String label;
  final IconData icon;
  final bool primary;
  final bool disabled;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bg = primary ? theme.controlActiveBg : theme.cardSurfaceBg;
    final fg = primary ? theme.controlActiveFg : theme.textPrimary;
    return Semantics(
      button: true,
      enabled: !disabled,
      label: label,
      child: Opacity(
        opacity: disabled ? 0.45 : 1.0,
        child: SpringPressable(
          key: buttonKey,
          onTap: disabled ? null : onTap,
          borderRadius: 999,
          rippleColor: theme.accent,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: bg,
              border: primary
                  ? null
                  : Border.all(
                      color: theme.cardBorderColor,
                      width: theme.cardBorderWidth,
                    ),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(icon, size: 15, color: fg),
                  const SizedBox(width: 5),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: fg,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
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

/// 极净标题 / 水印 / 短句编辑半屏弹层。
class _CollageTextEditorSheet extends StatefulWidget {
  const _CollageTextEditorSheet({
    required this.theme,
    required this.initialConfig,
  });

  final AdaptivePhotoTheme theme;
  final CollageStudioConfig initialConfig;

  @override
  State<_CollageTextEditorSheet> createState() =>
      _CollageTextEditorSheetState();
}

class _CollageTextEditorSheetState extends State<_CollageTextEditorSheet> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _metaCtrl;
  late final TextEditingController _whisperCtrl;
  late bool _showWatermark;

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: widget.initialConfig.title);
    _metaCtrl = TextEditingController(text: widget.initialConfig.metaLine);
    _whisperCtrl = TextEditingController(text: widget.initialConfig.whisperNote);
    _showWatermark = widget.initialConfig.showWatermark;
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _metaCtrl.dispose();
    _whisperCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;

    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '编辑标题与水印',
                        style: ThemeTypography.sectionHeadingStyle(
                          color: theme.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        setState(() => _showWatermark = !_showWatermark);
                      },
                      child: Text(
                        _showWatermark ? '隐藏水印' : '显示水印',
                        style: TextStyle(color: theme.accent, fontSize: 12.5),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  key: const Key('collage_title_input'),
                  controller: _titleCtrl,
                  maxLength: 28,
                  style: TextStyle(color: theme.textPrimary, fontSize: 14),
                  decoration: InputDecoration(
                    labelText: '出版标题',
                    labelStyle: TextStyle(color: theme.textSecondary),
                    counterText: '',
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: theme.cardBorderColor),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: theme.accent),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('collage_meta_input'),
                  controller: _metaCtrl,
                  maxLength: 36,
                  style: TextStyle(color: theme.textPrimary, fontSize: 13.5),
                  decoration: InputDecoration(
                    labelText: '日期与地点角标',
                    labelStyle: TextStyle(color: theme.textSecondary),
                    counterText: '',
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: theme.cardBorderColor),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: theme.accent),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('collage_whisper_input'),
                  controller: _whisperCtrl,
                  maxLength: 60,
                  maxLines: 2,
                  style: TextStyle(color: theme.textPrimary, fontSize: 13.5),
                  decoration: InputDecoration(
                    labelText: '底部悄悄话短句',
                    labelStyle: TextStyle(color: theme.textSecondary),
                    counterText: '',
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: theme.cardBorderColor),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: theme.accent),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                clampResponsiveTextScale(
                  context: context,
                  maxScale: 1.25,
                  child: IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Expanded(
                          child: SpringPressable(
                            onTap: () {
                              if (ModalRoute.of(context)?.isCurrent == true) {
                                Navigator.of(context).pop();
                              }
                            },
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: Container(
                              constraints: const BoxConstraints(minHeight: 44),
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: theme.surfaceSecondary,
                                border: Border.all(
                                  color: theme.cardBorderColor,
                                  width: theme.cardBorderWidth,
                                ),
                              ),
                              child: Text(
                                '取消',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.metaStyle(
                                  color: theme.textSecondary,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: SpringPressable(
                            key: const Key('collage_text_apply_btn'),
                            onTap: () {
                              if (ModalRoute.of(context)?.isCurrent != true) {
                                return;
                              }
                              Navigator.of(context).pop(
                                widget.initialConfig.copyWith(
                                  title: _titleCtrl.text.trim(),
                                  metaLine: _metaCtrl.text.trim(),
                                  whisperNote: _whisperCtrl.text.trim(),
                                  showWatermark: _showWatermark,
                                ),
                              );
                            },
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: Container(
                              constraints: const BoxConstraints(minHeight: 44),
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: theme.controlActiveBg,
                              ),
                              child: Text(
                                '应用排版',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.metaStyle(
                                  color: theme.controlActiveFg,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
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
          ),
        );
  }
}

/// 严格仅读取公开活跃相册的内置选图器（绝不暴露回收站与私密暗室）。
class _PublicLibraryPhotoPickerSheet extends StatefulWidget {
  const _PublicLibraryPhotoPickerSheet({
    required this.theme,
    required this.libraryStore,
    required this.initialSelected,
    required this.minCount,
    required this.maxCount,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final List<LibraryPhotoEntry> initialSelected;
  final int minCount;
  final int maxCount;

  @override
  State<_PublicLibraryPhotoPickerSheet> createState() =>
      _PublicLibraryPhotoPickerSheetState();
}

class _PublicLibraryPhotoPickerSheetState
    extends State<_PublicLibraryPhotoPickerSheet> {
  String? _filterAlbumId;
  late final List<LibraryPhotoEntry> _picked;

  @override
  void initState() {
    super.initState();
    _picked = List<LibraryPhotoEntry>.from(widget.initialSelected);
  }

  String _keyOf(LibraryPhotoEntry e) => '${e.album.albumId}::${e.photo.id}';

  int _indexOfPicked(LibraryPhotoEntry entry) {
    final targetKey = _keyOf(entry);
    return _picked.indexWhere((e) => _keyOf(e) == targetKey);
  }

  void _toggleEntry(LibraryPhotoEntry entry) {
    final idx = _indexOfPicked(entry);
    if (idx >= 0) {
      V3HapticsBridge.trigger('light_tap');
      setState(() => _picked.removeAt(idx));
      return;
    }
    if (_picked.length >= widget.maxCount) {
      GlassToast.show(
        context,
        '最多选择 ${widget.maxCount} 张照片',
        theme: widget.theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    setState(() => _picked.add(entry));
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final screenSize = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final publicAlbums = widget.libraryStore.albums;
    final List<LibraryPhotoEntry> visibleEntries = _filterAlbumId == null
        ? widget.libraryStore.allPhotoEntries()
        : (widget.libraryStore
                .albumById(_filterAlbumId!)
                ?.photos
                .map(
                  (p) => LibraryPhotoEntry(
                    album: widget.libraryStore.albumById(_filterAlbumId!)!,
                    photo: p,
                  ),
                )
                .toList(growable: false) ??
            const <LibraryPhotoEntry>[]);

    final canConfirm = _picked.length >= widget.minCount;
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
      context,
    );
    final double phoneSheetH = math.max(
      220.0,
      math.min(screenSize.height * 0.72, screenSize.height - 96.0),
    );

    final Widget pickerContent = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        clampResponsiveTextScale(
          context: context,
          maxScale: 1.25,
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '选择公开照片（${_picked.length}/${widget.maxCount}）',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: theme.textPrimary,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                  ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                ),
              ),
              const SizedBox(width: 8),
              Semantics(
                button: true,
                enabled: canConfirm,
                label: '确定',
                child: SpringPressable(
                  key: const Key('collage_picker_confirm_btn'),
                  onTap: canConfirm
                      ? () {
                          if (ModalRoute.of(context)?.isCurrent == true) {
                            Navigator.of(context).pop(_picked);
                          }
                        }
                      : null,
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 40),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: canConfirm
                          ? theme.controlActiveBg
                          : theme.surfaceSecondary,
                    ),
                    child: Text(
                      '确定',
                      style: ThemeTypography.metaStyle(
                        color: canConfirm
                            ? theme.controlActiveFg
                            : theme.textSecondary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (publicAlbums.length > 1) ...<Widget>[
          const SizedBox(height: 10),
          clampResponsiveTextScale(
            context: context,
            maxScale: 1.25,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: <Widget>[
                  _buildAlbumChip(
                    label: '全部公开',
                    active: _filterAlbumId == null,
                    theme: theme,
                    onTap: () => setState(() => _filterAlbumId = null),
                  ),
                  for (final album in publicAlbums) ...<Widget>[
                    const SizedBox(width: 6),
                    _buildAlbumChip(
                      label: album.title,
                      active: _filterAlbumId == album.albumId,
                      theme: theme,
                      onTap: () =>
                          setState(() => _filterAlbumId = album.albumId),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 10),
        Expanded(
          child: LayoutBuilder(
            builder: (context, gridConstraints) {
              final double availW =
                  gridConstraints.maxWidth.isFinite &&
                      gridConstraints.maxWidth > 0
                  ? gridConstraints.maxWidth
                  : screenSize.width;
              final int gridCols = (availW / 110.0).floor().clamp(3, 5);
              return GridView.builder(
                physics: const BouncingScrollPhysics(),
                itemCount: visibleEntries.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: gridCols,
                  crossAxisSpacing: 6,
                  mainAxisSpacing: 6,
                ),
                itemBuilder: (context, index) {
                  final entry = visibleEntries[index];
                  final pickedIdx = _indexOfPicked(entry);
                  final selected = pickedIdx >= 0;
                  return GestureDetector(
                    key: ValueKey<String>(
                      'collage_picker_photo_${entry.photo.id}',
                    ),
                    onTap: () => _toggleEntry(entry),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          Image(
                            image: PhotoImageProviders.stillForTier(
                              entry.photo.assetPath,
                              tier: PhotoDecodeTier.microGrid,
                              logicalScreenWidth: availW / gridCols,
                              devicePixelRatio: dpr,
                              isAnimated: entry.photo.isAnimatedImage,
                              sha256: entry.photo.sha256,
                            ),
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) => ColoredBox(
                              color: theme.surfaceSecondary,
                            ),
                          ),
                          if (selected)
                            Positioned.fill(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: theme.accent,
                                    width: 2.2,
                                  ),
                                  color: theme.accent.withValues(alpha: 0.16),
                                ),
                              ),
                            ),
                          Positioned(
                            top: 5,
                            right: 5,
                            child: Container(
                              width: 20,
                              height: 20,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: selected
                                    ? theme.controlActiveBg
                                    : const Color(0x7A1E1B18),
                                border: Border.all(
                                  color: Colors.white,
                                  width: 1.2,
                                ),
                              ),
                              child: selected
                                  ? Text(
                                      '${pickedIdx + 1}',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w600,
                                        fontFeatures:
                                            ThemeTypography.tabularFigures,
                                      ),
                                    )
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );

    if (isDesktopModal) {
      return pickerContent;
    }
    return SizedBox(height: phoneSheetH, child: pickerContent);
  }

  Widget _buildAlbumChip({
    required String label,
    required bool active,
    required AdaptivePhotoTheme theme,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 32),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: active ? theme.controlActiveBg : theme.surfaceSecondary,
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: ThemeTypography.metaStyle(
            color: active ? theme.controlActiveFg : theme.textSecondary,
            fontSize: 11.4,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}
