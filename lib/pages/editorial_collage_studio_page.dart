import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/collage_template_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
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
import '../widgets/editorial_bounding_box_editor.dart';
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
  static const double snapBackScaleThreshold = 1.04;
  static const double singleFingerPanDeadZone = 6.0;
  static const double pinchScaleDeadZone = 0.025;

  final double scale;
  final Offset offset;

  bool get isIdentity =>
      (scale - 1.0).abs() < 0.005 &&
      offset.dx.abs() < 0.5 &&
      offset.dy.abs() < 0.5;

  /// 精确无露白边界公式：槽位 `(slotSize.width, slotSize.height)` 在缩放 `s >= 1.0` 下，
  /// 允许的屏幕逻辑像素最大平移余量严格为 `(s - 1.0) * slotW * 0.5` 与 `(s - 1.0) * slotH * 0.5`。
  /// 当 `s <= 1.001` 时恒为 `Offset.zero`，物理上 100% 杜绝未放大图片被拖离画框露白。
  static Offset maxPanPixelsForSlot({
    required double scale,
    required Size slotSize,
  }) {
    if (!scale.isFinite || scale <= 1.001) return Offset.zero;
    final double w = slotSize.width.isFinite && slotSize.width > 0.0
        ? slotSize.width
        : 0.0;
    final double h = slotSize.height.isFinite && slotSize.height > 0.0
        ? slotSize.height
        : 0.0;
    return Offset(
      math.max(0.0, (scale - 1.0) * w * 0.5),
      math.max(0.0, (scale - 1.0) * h * 0.5),
    );
  }

  /// 将归一化坐标系中的 [offset] 严格钳制在当前槽位尺寸与缩放倍率对应的无露白区间内。
  static Offset clampNormalizedOffset({
    required Offset offset,
    required double scale,
    required Size slotSize,
    required double scaleFactor,
  }) {
    final Offset maxPx = maxPanPixelsForSlot(scale: scale, slotSize: slotSize);
    if (maxPx == Offset.zero) return Offset.zero;
    final double safeFactor = scaleFactor > 0.05 ? scaleFactor : 1.0;
    final double maxNormX = maxPx.dx / safeFactor;
    final double maxNormY = maxPx.dy / safeFactor;
    return Offset(
      offset.dx.clamp(-maxNormX, maxNormX),
      offset.dy.clamp(-maxNormY, maxNormY),
    );
  }

  /// 松手后的归位与吸正目标：
  /// - 若 `scale < 1.04`，吸正回落至 `1.0× + Offset.zero`；
  /// - 否则同步夹紧至合法无露白边界，贴近中心轴 `<= 3.0` 时轻吸正居中。
  static CollageSlotTransform resolveSettledTransform({
    required CollageSlotTransform current,
    required Size slotSize,
    required double scaleFactor,
    bool snapCenter = true,
  }) {
    final double clampedScale = current.scale.clamp(minScale, maxScale);
    if (clampedScale < snapBackScaleThreshold) {
      return CollageSlotTransform.identity;
    }
    Offset clamped = clampNormalizedOffset(
      offset: current.offset,
      scale: clampedScale,
      slotSize: slotSize,
      scaleFactor: scaleFactor,
    );
    if (snapCenter) {
      if (clamped.dx.abs() <= 3.0) {
        clamped = Offset(0.0, clamped.dy);
      }
      if (clamped.dy.abs() <= 3.0) {
        clamped = Offset(clamped.dx, 0.0);
      }
    }
    return CollageSlotTransform(scale: clampedScale, offset: clamped);
  }

  /// 计算磁吸居中吸附结果：当平移偏移落入中心 `±threshold` 区间时自动吸附至 `0.0` 并返回辅助线状态。
  static ({Offset offset, bool snappedX, bool snappedY}) applyMagneticSnap(
    Offset raw, {
    double maxOffset = 90.0,
    double? maxOffsetX,
    double? maxOffsetY,
    double threshold = defaultSnapThreshold,
  }) {
    final double limitX = math.max(0.0, maxOffsetX ?? maxOffset);
    final double limitY = math.max(0.0, maxOffsetY ?? maxOffset);
    final double clampedX = raw.dx.clamp(-limitX, limitX);
    final double clampedY = raw.dy.clamp(-limitY, limitY);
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
/// 拼图工坊导出生命周期可观测事件（供测试与诊断精准跟踪各导出阶段耗时及落盘状态）。
@immutable
class CollageExportEvent {
  const CollageExportEvent({
    required this.phase,
    this.ok = true,
    this.tempPath,
    this.width,
    this.height,
    this.fileSizeBytes,
    this.errorCode,
  });

  /// `'started' | 'frame_settled' | 'png_captured' | 'temp_file_written' | 'gallery_saved' | 'shared' | 'failed'`
  final String phase;
  final bool ok;
  final String? tempPath;
  final int? width;
  final int? height;
  final int? fileSizeBytes;
  final String? errorCode;
}

class EditorialCollageStudioPage extends StatefulWidget {
  const EditorialCollageStudioPage({
    super.key,
    required this.theme,
    required this.libraryStore,
    this.initialEntries = const <LibraryPhotoEntry>[],
    this.initialTemplate,
    this.cameraService,
    this.mediaService,
    this.onExportEvent,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final List<LibraryPhotoEntry> initialEntries;
  final CollageTemplateKind? initialTemplate;
  final OverlayCameraService? cameraService;
  final MediaImportService? mediaService;
  final ValueChanged<CollageExportEvent>? onExportEvent;

  static bool isVaultDirectoryPath(String dirPath) {
    final normalized = dirPath.trim().replaceAll('\\', '/').toLowerCase();
    return normalized.contains('/private_vault') ||
        normalized.contains('/vault_media') ||
        normalized.contains('/vault_thumbs') ||
        normalized.endsWith('/vault');
  }

  /// 解析拼图同框成品入库的可写私有相册目录：
  /// 1. 优先复用左右选图任一本机照片所在公开目录；
  /// 2. 若左右两张均为伴侣同步照片（`sync://`），回查当前公开图库任一本机照片所在目录；
  /// 3. 若整库均无本机文件（全为 `sync://` 或内置资源），调用原生 `getUserPhotosDir` 解析 `filesDir/user_photos`。
  static Future<Directory?> resolveWritablePhotoLibraryDir({
    required PhotoItem left,
    required PhotoItem right,
    required AlbumLibraryStore libraryStore,
    required MediaImportService mediaService,
  }) async {
    Future<Directory?> checkCandidatePhoto(PhotoItem photo) async {
      if (!photo.isLocalFile) return null;
      final parent = File(photo.assetPath.trim()).parent;
      if (isVaultDirectoryPath(parent.path)) return null;
      try {
        if (await parent.exists()) {
          return parent;
        }
      } catch (_) {}
      return null;
    }

    for (final photo in <PhotoItem>[left, right]) {
      final hit = await checkCandidatePhoto(photo);
      if (hit != null) return hit;
    }

    for (final album in libraryStore.albums) {
      for (final photo in album.photos) {
        final hit = await checkCandidatePhoto(photo);
        if (hit != null) return hit;
      }
    }

    final nativeDir = await mediaService.resolveUserPhotosDirectory();
    if (nativeDir != null && !isVaultDirectoryPath(nativeDir.path)) {
      return nativeDir;
    }
    return null;
  }

  @override
  State<EditorialCollageStudioPage> createState() =>
      _EditorialCollageStudioPageState();
}

class _EditorialCollageStudioPageState
    extends State<EditorialCollageStudioPage> {
  final GlobalKey _canvasBoundaryKey = GlobalKey();
  final GlobalKey _bboxStageKey = GlobalKey();
  final Map<int, GlobalKey> _slotAnchorKeys = <int, GlobalKey>{};
  late List<LibraryPhotoEntry> _selectedEntries;
  late CollageStudioConfig _config;
  final Map<String, ValueNotifier<CollageSlotTransform>>
  _slotTransformNotifiers = <String, ValueNotifier<CollageSlotTransform>>{};
  final ValueNotifier<bool> _bboxDragLockedNotifier = ValueNotifier<bool>(
    false,
  );
  final Set<String> _touchedAssetPaths = <String>{};
  ImageConfiguration _cachedImageConfig = ImageConfiguration.empty;
  bool _exporting = false;
  bool _sheetOpen = false;
  bool _remoteDraggingLeft = false;
  bool _remoteDraggingRight = false;
  bool _remoteSnapX = false;
  bool _remoteSnapY = false;

  // V11.6 平板专属 4 角柄磁吸选框与右侧构图快捷栏状态（手机端绝不消费）
  int? _selectedSlotIndex;
  Rect? _selectedSlotRect;
  bool _measureScheduled = false;
  Size? _lastMeasuredViewportSize;
  BoundingBoxAspectPreset _tabletAspectPreset = BoundingBoxAspectPreset.auto;
  bool _magneticGuidesEnabled = true;
  bool _activeSlotInteracting = false;
  bool _activeSlotSnappedX = false;
  bool _activeSlotSnappedY = false;

  GlobalKey _anchorKeyForSlot(int slotIndex) =>
      _slotAnchorKeys.putIfAbsent(slotIndex, GlobalKey.new);

  ValueNotifier<CollageSlotTransform> _transformNotifierForPhoto(
    String photoId,
  ) {
    return _slotTransformNotifiers.putIfAbsent(
      photoId,
      () => ValueNotifier<CollageSlotTransform>(CollageSlotTransform.identity),
    );
  }

  CollageSlotTransform _transformForPhoto(String photoId) =>
      _slotTransformNotifiers[photoId]?.value ?? CollageSlotTransform.identity;

  void _updateSlotTransform(String photoId, CollageSlotTransform next) {
    final ValueNotifier<CollageSlotTransform>? existing =
        _slotTransformNotifiers[photoId];
    if (existing == null && next.isIdentity) return;
    final ValueNotifier<CollageSlotTransform> notifier =
        existing ?? _transformNotifierForPhoto(photoId);
    if ((notifier.value.scale - next.scale).abs() < 1e-6 &&
        notifier.value.offset == next.offset) {
      return;
    }
    notifier.value = next;
  }

  @override
  void dispose() {
    for (final notifier in _slotTransformNotifiers.values) {
      notifier.dispose();
    }
    _slotTransformNotifiers.clear();
    _bboxDragLockedNotifier.dispose();
    PhotoImageProviders.releaseHighResViewerCache(
      assetPaths: _touchedAssetPaths,
      configuration: _cachedImageConfig,
    );
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cachedImageConfig = createLocalImageConfiguration(context);
  }

  double _slotAspectFor({
    required bool isTabletDevice,
    required double defaultRatio,
    bool isDualSideBySide = false,
  }) {
    if (!isTabletDevice) return defaultRatio;
    final double? presetRatio = _tabletAspectPreset.aspectRatio;
    if (presetRatio == null) return defaultRatio;
    if (isDualSideBySide) {
      // 左右双拼模板保护：单半格至少保持预设竖比，总画框按双半格宽比约束，杜绝被压扁成 3:8 纸片人
      return (presetRatio * 2.0).clamp(1.08, 1.85);
    }
    return presetRatio;
  }

  double _selectedSlotCornerRadius() {
    switch (_config.template) {
      case CollageTemplateKind.editorialSpread:
        return 8.0;
      case CollageTemplateKind.filmRoll35mm:
        return 6.0;
      case CollageTemplateKind.polaroidDesk:
        return 5.0;
      case CollageTemplateKind.remoteOldPhotoComposite:
        return 12.0;
    }
  }

  Rect? _measureSlotRectSync(int slotIndex) {
    final stageRender =
        _bboxStageKey.currentContext?.findRenderObject() as RenderBox?;
    final slotRender =
        _slotAnchorKeys[slotIndex]?.currentContext?.findRenderObject()
            as RenderBox?;
    if (stageRender == null ||
        slotRender == null ||
        !stageRender.hasSize ||
        !slotRender.hasSize ||
        !stageRender.attached ||
        !slotRender.attached) {
      return null;
    }
    final Offset p0 = stageRender.globalToLocal(
      slotRender.localToGlobal(Offset.zero),
    );
    final Offset p1 = stageRender.globalToLocal(
      slotRender.localToGlobal(Offset(slotRender.size.width, 0.0)),
    );
    final Offset p2 = stageRender.globalToLocal(
      slotRender.localToGlobal(Offset(0.0, slotRender.size.height)),
    );
    final Offset p3 = stageRender.globalToLocal(
      slotRender.localToGlobal(
        Offset(slotRender.size.width, slotRender.size.height),
      ),
    );
    final double left = math.min(math.min(p0.dx, p1.dx), math.min(p2.dx, p3.dx));
    final double right = math.max(
      math.max(p0.dx, p1.dx),
      math.max(p2.dx, p3.dx),
    );
    final double top = math.min(math.min(p0.dy, p1.dy), math.min(p2.dy, p3.dy));
    final double bottom = math.max(
      math.max(p0.dy, p1.dy),
      math.max(p2.dy, p3.dy),
    );
    final Rect rect = Rect.fromLTRB(left, top, right, bottom);
    if (rect.width <= 1.0 || rect.height <= 1.0) return null;
    return rect;
  }

  static bool _rectsClose(Rect? a, Rect? b) {
    if (a == null && b == null) return true;
    if (a == null || b == null) return false;
    return (a.left - b.left).abs() <= 0.5 &&
        (a.top - b.top).abs() <= 0.5 &&
        (a.right - b.right).abs() <= 0.5 &&
        (a.bottom - b.bottom).abs() <= 0.5;
  }

  void _scheduleMeasureSelectedSlot() {
    if (_measureScheduled || _selectedSlotIndex == null) return;
    _measureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureScheduled = false;
      if (!mounted) return;
      final int? idx = _selectedSlotIndex;
      if (idx == null) return;
      final Rect? measured = _measureSlotRectSync(idx);
      if (measured != null && !_rectsClose(measured, _selectedSlotRect)) {
        setState(() => _selectedSlotRect = measured);
      }
    });
  }

  void _selectSlot(int slotIndex) {
    if (_exporting) return;
    final activePhotos = _effectivePhotosForTemplate;
    if (slotIndex < 0 || slotIndex >= activePhotos.length) return;
    V3HapticsBridge.trigger('light_tap');
    final Rect? syncRect = _measureSlotRectSync(slotIndex);
    setState(() {
      _selectedSlotIndex = slotIndex;
      _selectedSlotRect = syncRect;
      _activeSlotInteracting = false;
      _activeSlotSnappedX = false;
      _activeSlotSnappedY = false;
    });
    _scheduleMeasureSelectedSlot();
  }

  void _clearSelectedSlot() {
    if (_selectedSlotIndex == null &&
        _selectedSlotRect == null &&
        !_activeSlotInteracting) {
      return;
    }
    setState(() {
      _selectedSlotIndex = null;
      _selectedSlotRect = null;
      _activeSlotInteracting = false;
      _activeSlotSnappedX = false;
      _activeSlotSnappedY = false;
    });
  }

  void _selectTabletAspectPreset(BoundingBoxAspectPreset preset) {
    if (_exporting) return;
    V3HapticsBridge.trigger('light_tap');
    final activePhotos = _effectivePhotosForTemplate;
    final BoundingBoxAspectPreset nextPreset = _tabletAspectPreset == preset
        ? BoundingBoxAspectPreset.auto
        : preset;
    setState(() {
      _tabletAspectPreset = nextPreset;
      if (_selectedSlotIndex == null &&
          _hasEnoughPhotos &&
          activePhotos.isNotEmpty) {
        _selectedSlotIndex = 0;
      }
    });
    _scheduleMeasureSelectedSlot();
  }

  void _resetSelectedOrAllSlotsToCenter() {
    if (_exporting) return;
    V3HapticsBridge.trigger('light_tap');
    final activePhotos = _effectivePhotosForTemplate;
    setState(() {
      final int? idx = _selectedSlotIndex;
      if (idx != null && idx >= 0 && idx < activePhotos.length) {
        _updateSlotTransform(
          activePhotos[idx].photo.id,
          CollageSlotTransform.identity,
        );
      } else {
        for (final notifier in _slotTransformNotifiers.values) {
          if (!notifier.value.isIdentity) {
            notifier.value = CollageSlotTransform.identity;
          }
        }
      }
      if (_config.template == CollageTemplateKind.remoteOldPhotoComposite) {
        _config = _config.copyWith(
          leftOffsetX: 0.0,
          leftOffsetY: 0.0,
          rightOffsetX: 0.0,
          rightOffsetY: 0.0,
        );
      }
      _activeSlotInteracting = false;
      _activeSlotSnappedX = false;
      _activeSlotSnappedY = false;
      _remoteSnapX = false;
      _remoteSnapY = false;
    });
    _scheduleMeasureSelectedSlot();
  }

  void _toggleMagneticGuides() {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _magneticGuidesEnabled = !_magneticGuidesEnabled;
      if (!_magneticGuidesEnabled) {
        _activeSlotSnappedX = false;
        _activeSlotSnappedY = false;
        _remoteSnapX = false;
        _remoteSnapY = false;
      }
    });
  }

  void _handleSlotInteractionSnapChanged(
    int slotIndex,
    bool interacting,
    bool snappedX,
    bool snappedY,
  ) {
    if (_selectedSlotIndex != slotIndex && interacting) {
      final Rect? syncRect = _measureSlotRectSync(slotIndex);
      setState(() {
        _selectedSlotIndex = slotIndex;
        if (syncRect != null) _selectedSlotRect = syncRect;
        _activeSlotInteracting = interacting;
        _activeSlotSnappedX = snappedX;
        _activeSlotSnappedY = snappedY;
      });
      _scheduleMeasureSelectedSlot();
      return;
    }
    if (_activeSlotInteracting == interacting &&
        _activeSlotSnappedX == snappedX &&
        _activeSlotSnappedY == snappedY) {
      return;
    }
    setState(() {
      _activeSlotInteracting = interacting;
      _activeSlotSnappedX = snappedX;
      _activeSlotSnappedY = snappedY;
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
    _scheduleMeasureSelectedSlot();
  }

  OverlayCameraService get _cameraService =>
      widget.cameraService ?? OverlayCameraService.instance;
  MediaImportService get _mediaService =>
      widget.mediaService ?? MediaImportService.instance;

  @override
  void initState() {
    super.initState();
    _selectedEntries = widget.initialEntries.take(6).toList();
    for (final entry in _selectedEntries) {
      _touchedAssetPaths.add(entry.photo.assetPath);
    }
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
    if (_exporting || _sheetOpen) return;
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

    _sheetOpen = true;
    final List<LibraryPhotoEntry>? picked;
    try {
      picked = await showGalleryModalSheet<List<LibraryPhotoEntry>>(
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
    } finally {
      _sheetOpen = false;
    }
    if (!mounted || picked == null || picked.isEmpty) return;
    setState(() {
      _selectedSlotIndex = null;
      _selectedSlotRect = null;
      _activeSlotInteracting = false;
      _activeSlotSnappedX = false;
      _activeSlotSnappedY = false;
      _selectedEntries = picked!.take(6).toList();
      for (final entry in _selectedEntries) {
        _touchedAssetPaths.add(entry.photo.assetPath);
      }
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
    if (_exporting || _sheetOpen) return;
    V3HapticsBridge.trigger('light_tap');
    _sheetOpen = true;
    final CollageStudioConfig? updated;
    try {
      updated = await showGalleryModalSheet<CollageStudioConfig>(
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
    } finally {
      _sheetOpen = false;
    }
    if (!mounted || updated == null) return;
    setState(() => _config = updated!);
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

  Future<({String path, int width, int height, int fileSizeBytes})?>
  _renderCanvasToTempPngDetails() async {
    final boundary =
        _canvasBoundaryKey.currentContext?.findRenderObject()
            as RenderRepaintBoundary?;
    if (boundary == null ||
        !boundary.attached ||
        !boundary.hasSize ||
        boundary.size.isEmpty) {
      return null;
    }
    if (boundary.debugNeedsPaint) {
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted ||
          !boundary.attached ||
          !boundary.hasSize ||
          boundary.size.isEmpty) {
        return null;
      }
    }

    // 按画布实际尺寸动态限幅像素比（长边 <= 2400px），防止超长胶片卷导出 OOM
    final size = boundary.size;
    final maxSide = math.max(size.width, size.height).clamp(1.0, 4000.0);
    final double pixelRatio = (2400.0 / maxSide).clamp(1.0, 2.8);

    final ui.Image image = await boundary.toImage(pixelRatio: pixelRatio);
    final int outWidth = image.width;
    final int outHeight = image.height;
    Uint8List? bytes;
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      bytes = byteData?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
    if (bytes == null || bytes.isEmpty) return null;
    widget.onExportEvent?.call(
      CollageExportEvent(
        phase: 'png_captured',
        ok: true,
        width: outWidth,
        height: outHeight,
        fileSizeBytes: bytes.length,
      ),
    );

    final dir = await _mediaService.resolveExportCacheDirectory();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    unawaited(_pruneStaleSharedExports(dir));
    final ts = DateTime.now().millisecondsSinceEpoch;
    final fileName = 'withyou_${_config.template.id}_$ts.png';
    final outFile = File('${dir.path}${Platform.pathSeparator}$fileName');
    await outFile.writeAsBytes(bytes, flush: true);
    widget.onExportEvent?.call(
      CollageExportEvent(
        phase: 'temp_file_written',
        ok: true,
        tempPath: outFile.path,
        width: outWidth,
        height: outHeight,
        fileSizeBytes: bytes.length,
      ),
    );
    return (
      path: outFile.path,
      width: outWidth,
      height: outHeight,
      fileSizeBytes: bytes.length,
    );
  }

  Future<String?> _renderCanvasToTempPngFile() async {
    final rendered = await _renderCanvasToTempPngDetails();
    return rendered?.path;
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
    final leftScale = _transformForPhoto(left.id).scale;
    final rightScale = _transformForPhoto(right.id).scale;
    return left.isLocalFile &&
        right.isLocalFile &&
        _config.leftOffsetX.abs() < 0.01 &&
        _config.leftOffsetY.abs() < 0.01 &&
        _config.rightOffsetX.abs() < 0.01 &&
        _config.rightOffsetY.abs() < 0.01 &&
        (leftScale - 1.0).abs() < 0.01 &&
        (rightScale - 1.0).abs() < 0.01;
  }

  Future<Directory?> _resolveWritablePhotoLibraryDir(
    PhotoItem left,
    PhotoItem right,
  ) => EditorialCollageStudioPage.resolveWritablePhotoLibraryDir(
    left: left,
    right: right,
    libraryStore: widget.libraryStore,
    mediaService: _mediaService,
  );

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
    final bool useNativeCompose = _canUseNativeRemoteCompose;
    setState(() {
      _exporting = true;
      _selectedSlotIndex = null;
      _selectedSlotRect = null;
      _activeSlotInteracting = false;
      _activeSlotSnappedX = false;
      _activeSlotSnappedY = false;
    });
    String? tempPath;
    try {
      V3HapticsBridge.trigger('light_tap');
      ImportedPhotoRecord? recordToSave;
      if (useNativeCompose) {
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
        recordToSave = composeRes.record!;
      } else {
        // 槽位存在缩放或偏移（或非本地原图）时，等待隐藏选框的首帧提交后走画布截图所见即所得保存。
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
        final rendered = await _renderCanvasToTempPngDetails();
        if (!mounted) return;
        if (rendered == null || rendered.path.isEmpty) {
          GlassToast.show(
            context,
            '生成同框成品失败，请稍后重试',
            theme: _canvasTheme,
            icon: Icons.error_outline_rounded,
          );
          return;
        }
        tempPath = rendered.path;
        final targetAlbumId =
            widget.libraryStore.albumById(leftEntry.album.albumId) != null
            ? leftEntry.album.albumId
            : widget.libraryStore.albums.firstOrNull?.albumId;
        final persistDir = await _resolveWritablePhotoLibraryDir(
          leftEntry.photo,
          rightEntry.photo,
        );
        if (!mounted) return;
        if (persistDir != null && targetAlbumId != null) {
          final now = DateTime.now();
          final ts = now.millisecondsSinceEpoch;
          final persistedPath =
              '${persistDir.path}${Platform.pathSeparator}withyou_remote_composite_$ts.png';
          await File(tempPath).copy(persistedPath);
          if (!mounted) return;
          final String aspectHint = rendered.width > rendered.height
              ? 'landscape'
              : (rendered.height > rendered.width ? 'portrait' : 'square');
          final String dateLabel =
              '${now.year}.${now.month.toString().padLeft(2, '0')}.${now.day.toString().padLeft(2, '0')}';
          final String timeLabel =
              '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
          recordToSave = ImportedPhotoRecord(
            path: persistedPath,
            width: rendered.width,
            height: rendered.height,
            aspectHint: aspectHint,
            dateLabel: dateLabel,
            timeLabel: timeLabel,
            createdAtMs: ts,
            fileSizeBytes: rendered.fileSizeBytes,
          );
        } else {
          final fileName =
              'withyou_${_config.template.id}_${DateTime.now().millisecondsSinceEpoch}.png';
          final result = await _mediaService.saveFileToGallery(
            tempPath,
            displayName: fileName,
            mimeType: 'image/png',
          );
          if (!mounted) return;
          if (result.ok) {
            V3HapticsBridge.trigger('heart_bloom');
            GlassToast.show(
              context,
              '旧照同框新图已保存至 ${result.label ?? '系统相册'}',
              theme: _canvasTheme,
              icon: Icons.check_circle_outline_rounded,
            );
          } else {
            GlassToast.show(
              context,
              '未能保存到系统相册，请检查存储权限',
              theme: _canvasTheme,
              icon: Icons.error_outline_rounded,
            );
          }
          return;
        }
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
      final records = <ImportedPhotoRecord>[recordToSave];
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
      if (tempPath != null) {
        unawaited(_safeDeleteTempFile(tempPath));
      }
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

    setState(() {
      _exporting = true;
      _selectedSlotIndex = null;
      _selectedSlotRect = null;
      _activeSlotInteracting = false;
      _activeSlotSnappedX = false;
      _activeSlotSnappedY = false;
    });
    widget.onExportEvent?.call(const CollageExportEvent(phase: 'started'));
    String? tempPath;
    bool ownsTempFile = false;
    try {
      V3HapticsBridge.trigger('light_tap');
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      widget.onExportEvent?.call(
        const CollageExportEvent(phase: 'frame_settled'),
      );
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
        if (!mounted) return;
        tempPath = await _renderCanvasToTempPngFile();
        ownsTempFile = tempPath != null;
      }

      if (!mounted) return;
      if (tempPath == null || tempPath.isEmpty) {
        widget.onExportEvent?.call(
          const CollageExportEvent(
            phase: 'failed',
            ok: false,
            errorCode: 'empty_temp_png',
          ),
        );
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
      widget.onExportEvent?.call(
        CollageExportEvent(
          phase: share ? 'shared' : 'gallery_saved',
          ok: result.ok,
          tempPath: tempPath,
          errorCode: result.ok ? null : (result.errorCode ?? 'save_failed'),
        ),
      );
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
    } catch (error) {
      DiagnosticLogService.instance.record(
        module: 'collage',
        action: share ? 'share' : 'save_gallery',
        code: error.runtimeType.toString(),
      );
      widget.onExportEvent?.call(
        CollageExportEvent(
          phase: 'failed',
          ok: false,
          tempPath: tempPath,
          errorCode: error.runtimeType.toString(),
        ),
      );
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
    final bool isTabletDevice = windowSpec.isTabletDevice;
    final bool isTabletLandscape = windowSpec.useLeftNavRail;
    final bool useSplit = windowSpec.useCompactSplit || isTabletLandscape;
    final bool isTabletPortrait = isTabletDevice && !isTabletLandscape;
    final bool isCompactHeight = windowSpec.isCompactHeight;
    final compact = screenWidth <= 345;
    final double hPad = useSplit
        ? windowSpec.horizontalPadding
        : (compact ? 14.0 : windowSpec.horizontalPadding);
    final activePhotos = _effectivePhotosForTemplate;
    final Color stageBackdrop = theme.surfaceSecondary.withValues(
      alpha: theme.isLight ? 0.56 : 0.42,
    );

    if (isTabletDevice && _lastMeasuredViewportSize != screenSize) {
      _lastMeasuredViewportSize = screenSize;
      if (_selectedSlotIndex != null) {
        _scheduleMeasureSelectedSlot();
      }
    }

    final bool hasValidSelection =
        isTabletDevice &&
        _hasEnoughPhotos &&
        _selectedSlotIndex != null &&
        _selectedSlotIndex! >= 0 &&
        _selectedSlotIndex! < activePhotos.length;
    final PhotoItem? selectedPhoto = hasValidSelection
        ? activePhotos[_selectedSlotIndex!].photo
        : null;
    final CollageSlotTransform selectedTransform = selectedPhoto != null
        ? _transformForPhoto(selectedPhoto.id)
        : CollageSlotTransform.identity;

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

    /// 严格分端门控：仅平板端挂载 EditorialBoundingBoxEditor，手机端 0 像素改动！
    Widget wrapTabletBoundingBox(Widget exportableCanvas) {
      if (!isTabletDevice) return exportableCanvas;

      Widget buildEditorFor(
        CollageSlotTransform liveTransform,
        Widget canvasChild,
      ) {
        final bool isRemoteComposite =
            _config.template == CollageTemplateKind.remoteOldPhotoComposite;
        final Offset effectiveOffset = isRemoteComposite
            ? (_selectedSlotIndex == 0
                  ? Offset(_config.leftOffsetX, _config.leftOffsetY)
                  : Offset(_config.rightOffsetX, _config.rightOffsetY))
            : liveTransform.offset;

        return EditorialBoundingBoxEditor(
          key: const Key('collage_tablet_bbox_editor'),
          stageKey: _bboxStageKey,
          theme: theme,
          selected: hasValidSelection && !_exporting,
          selectionRect: _selectedSlotRect,
          scale: liveTransform.scale,
          minScale: CollageSlotTransform.minScale,
          maxScale: CollageSlotTransform.maxScale,
          offset: effectiveOffset,
          aspectPreset: _tabletAspectPreset,
          magneticGuidesEnabled: _magneticGuidesEnabled,
          externalInteracting: _activeSlotInteracting,
          externalSnappedX: _activeSlotSnappedX,
          externalSnappedY: _activeSlotSnappedY,
          cornerRadius: _selectedSlotCornerRadius(),
          onDragActiveChanged: (active) {
            if (_bboxDragLockedNotifier.value != active) {
              _bboxDragLockedNotifier.value = active;
            }
          },
          onScaleChanged: selectedPhoto == null
              ? null
              : (nextScale) {
                  final double clampedScale = nextScale.clamp(
                    CollageSlotTransform.minScale,
                    CollageSlotTransform.maxScale,
                  );
                  final Size slotSize =
                      _selectedSlotRect?.size ??
                      (_selectedSlotIndex != null
                          ? _measureSlotRectSync(_selectedSlotIndex!)?.size
                          : null) ??
                      const Size(240.0, 240.0);
                  if (isRemoteComposite) {
                    // R1-U-07: 异地同框合拍统一单一数据源：
                    // _slotTransforms 仅存 scale（offset 恒为 Offset.zero），
                    // 偏移仅按 slotSize 统一换算并写入 _config.left/rightOffset。
                    _updateSlotTransform(
                      selectedPhoto.id,
                      CollageSlotTransform(
                        scale: clampedScale,
                        offset: Offset.zero,
                      ),
                    );
                    final bool isLeftSlot = _selectedSlotIndex == 0;
                    final double refWidth =
                        _config.compositeMode ==
                            RemoteCompositeMode.featherBlend
                        ? slotSize.width * 0.5
                        : slotSize.width;
                    final double remoteFactor = (refWidth / 180.0).clamp(
                      0.45,
                      2.2,
                    );
                    final Offset curRemote = isLeftSlot
                        ? Offset(_config.leftOffsetX, _config.leftOffsetY)
                        : Offset(_config.rightOffsetX, _config.rightOffsetY);
                    final Offset clampedRemote =
                        CollageSlotTransform.clampNormalizedOffset(
                          offset: curRemote,
                          scale: clampedScale,
                          slotSize: slotSize,
                          scaleFactor: remoteFactor,
                        );
                    if ((clampedRemote.dx - curRemote.dx).abs() > 1e-4 ||
                        (clampedRemote.dy - curRemote.dy).abs() > 1e-4) {
                      setState(() {
                        _config = isLeftSlot
                            ? _config.copyWith(
                                leftOffsetX: clampedRemote.dx,
                                leftOffsetY: clampedRemote.dy,
                              )
                            : _config.copyWith(
                                rightOffsetX: clampedRemote.dx,
                                rightOffsetY: clampedRemote.dy,
                              );
                      });
                    }
                    return;
                  }
                  final cur = _transformForPhoto(selectedPhoto.id);
                  final double refSide = math
                      .min(slotSize.width, slotSize.height)
                      .clamp(80.0, 600.0);
                  final double scaleFactor = (refSide / 240.0).clamp(0.4, 2.5);
                  final Offset clampedOffset =
                      CollageSlotTransform.clampNormalizedOffset(
                        offset: cur.offset,
                        scale: clampedScale,
                        slotSize: slotSize,
                        scaleFactor: scaleFactor,
                      );
                  _updateSlotTransform(
                    selectedPhoto.id,
                    CollageSlotTransform(
                      scale: clampedScale,
                      offset: clampedOffset,
                    ),
                  );
                },
          onResizeEnd: selectedPhoto == null
              ? null
              : () {
                  final cur = _transformForPhoto(selectedPhoto.id);
                  final Size slotSize =
                      _selectedSlotRect?.size ??
                      (_selectedSlotIndex != null
                          ? _measureSlotRectSync(_selectedSlotIndex!)?.size
                          : null) ??
                      const Size(240.0, 240.0);
                  if (isRemoteComposite) {
                    final bool isLeftSlot = _selectedSlotIndex == 0;
                    final double refWidth =
                        _config.compositeMode ==
                            RemoteCompositeMode.featherBlend
                        ? slotSize.width * 0.5
                        : slotSize.width;
                    final double remoteFactor = (refWidth / 180.0).clamp(
                      0.45,
                      2.2,
                    );
                    final Offset curRemote = isLeftSlot
                        ? Offset(_config.leftOffsetX, _config.leftOffsetY)
                        : Offset(_config.rightOffsetX, _config.rightOffsetY);
                    final CollageSlotTransform settled =
                        CollageSlotTransform.resolveSettledTransform(
                          current: CollageSlotTransform(
                            scale: cur.scale,
                            offset: curRemote,
                          ),
                          slotSize: slotSize,
                          scaleFactor: remoteFactor,
                          snapCenter: _magneticGuidesEnabled,
                        );
                    _updateSlotTransform(
                      selectedPhoto.id,
                      CollageSlotTransform(
                        scale: settled.scale,
                        offset: Offset.zero,
                      ),
                    );
                    if ((settled.offset.dx - curRemote.dx).abs() > 1e-4 ||
                        (settled.offset.dy - curRemote.dy).abs() > 1e-4) {
                      setState(() {
                        _config = isLeftSlot
                            ? _config.copyWith(
                                leftOffsetX: settled.offset.dx,
                                leftOffsetY: settled.offset.dy,
                              )
                            : _config.copyWith(
                                rightOffsetX: settled.offset.dx,
                                rightOffsetY: settled.offset.dy,
                              );
                      });
                    }
                    return;
                  }
                  final double refSide = math
                      .min(slotSize.width, slotSize.height)
                      .clamp(80.0, 600.0);
                  final double scaleFactor = (refSide / 240.0).clamp(0.4, 2.5);
                  final settled = CollageSlotTransform.resolveSettledTransform(
                    current: cur,
                    slotSize: slotSize,
                    scaleFactor: scaleFactor,
                    snapCenter: _magneticGuidesEnabled,
                  );
                  if (settled.scale != cur.scale ||
                      settled.offset != cur.offset) {
                    _updateSlotTransform(selectedPhoto.id, settled);
                  }
                },
          onDismissSelection: _clearSelectedSlot,
          child: canvasChild,
        );
      }

      if (selectedPhoto == null) {
        return buildEditorFor(selectedTransform, exportableCanvas);
      }
      return ValueListenableBuilder<CollageSlotTransform>(
        valueListenable: _transformNotifierForPhoto(selectedPhoto.id),
        child: exportableCanvas,
        builder: (context, liveTransform, canvasChild) =>
            buildEditorFor(liveTransform, canvasChild!),
      );
    }

    Widget buildCanvasStage({required double maxCanvasWidth}) {
      final Widget stageCanvasContent = Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: isTabletDevice ? maxCanvasWidth + 44.0 : maxCanvasWidth,
          ),
          child: _hasEnoughPhotos
              ? wrapTabletBoundingBox(
                  wrapExportableCanvas(
                    _buildTemplateCanvas(
                      context,
                      theme: theme,
                      photos: activePhotos,
                      isTabletDevice: isTabletDevice,
                    ),
                  ),
                )
              : Padding(
                  padding: isTabletDevice
                      ? const EdgeInsets.all(14)
                      : EdgeInsets.zero,
                  child: _buildNeedMorePhotosGuide(theme),
                ),
        ),
      );
      final Widget scrollBody = ValueListenableBuilder<bool>(
        valueListenable: _bboxDragLockedNotifier,
        child: stageCanvasContent,
        builder: (context, dragLocked, child) {
          return SingleChildScrollView(
            key: const PageStorageKey<String>('collage_canvas_scroll'),
            physics: dragLocked
                ? const NeverScrollableScrollPhysics()
                : const BouncingScrollPhysics(),
            padding: isTabletDevice
                ? const EdgeInsets.symmetric(horizontal: 20, vertical: 8)
                : const EdgeInsets.fromLTRB(20, 14, 20, 16),
            child: child,
          );
        },
      );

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
          child: isTabletDevice
              ? GestureDetector(
                  key: const Key('collage_bbox_dismiss_surface'),
                  behavior: HitTestBehavior.translucent,
                  onTap: hasValidSelection ? _clearSelectedSlot : null,
                  child: scrollBody,
                )
              : scrollBody,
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
                _selectedSlotIndex = null;
                _selectedSlotRect = null;
                _activeSlotInteracting = false;
                _activeSlotSnappedX = false;
                _activeSlotSnappedY = false;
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
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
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
          // 手机端 6 枚主题色圆点独占整行均布铺开（320/360/390dp 100% 零切半、无横滚裁切）
          Row(
            key: const Key('collage_theme_swatch_row'),
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: GalleryThemeId.values
                .map((id) => buildThemeSwatch(id, hitSize: 40.0))
                .toList(growable: false),
          ),
          const SizedBox(height: 4),
          Row(
            children: <Widget>[
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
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
                ),
              ),
              const SizedBox(width: 8),
              editTextBtn,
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

    Widget buildTabletCompositionQuickBar({required bool compactInline}) {
      final bool reduceMotion = AppMotion.reduceMotionOf(context);
      final Widget statusHintBadge = (hasValidSelection && selectedPhoto != null)
          ? ValueListenableBuilder<CollageSlotTransform>(
              valueListenable: _transformNotifierForPhoto(selectedPhoto.id),
              builder: (context, liveTransform, _) {
                return Text(
                  '第 ${_selectedSlotIndex! + 1} 张 · ${liveTransform.scale.toStringAsFixed(2)}×',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.monoMetaStyle(
                    color: theme.accent,
                    fontSize: 10.2,
                    fontWeight: FontWeight.w600,
                  ),
                );
              },
            )
          : Text(
              '点画布照片微调',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.monoMetaStyle(
                color: theme.textSecondary,
                fontSize: 10.2,
                fontWeight: FontWeight.w600,
              ),
            );

      Widget buildRatioBtn(BoundingBoxAspectPreset preset) {
        final bool active = _tabletAspectPreset == preset;
        return Semantics(
          button: true,
          selected: active,
          label: '画幅比例 ${preset.label}',
          child: SpringPressable(
            key: ValueKey<String>('collage_aspect_${preset.keySuffix}'),
            onTap: () => _selectTabletAspectPreset(preset),
            borderRadius: 12,
            rippleColor: theme.accent,
            child: AnimatedContainer(
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 160),
              constraints: const BoxConstraints(minHeight: 38),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                color: active
                    ? theme.controlActiveBg
                    : theme.surfaceSecondary.withValues(alpha: 0.78),
                border: Border.all(
                  color: active ? theme.controlActiveBg : theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  preset.label,
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.monoMetaStyle(
                    color: active ? theme.controlActiveFg : theme.textPrimary,
                    fontSize: 12.2,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
            ),
          ),
        );
      }

      final Widget resetCenterBtn = Semantics(
        button: true,
        label: '一键居中复位',
        child: SpringPressable(
          key: const Key('collage_reset_center_btn'),
          onTap: _resetSelectedOrAllSlotsToCenter,
          borderRadius: 12,
          rippleColor: theme.accent,
          child: Container(
            constraints: const BoxConstraints(minHeight: 38),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              color: theme.surfaceSecondary.withValues(alpha: 0.82),
              border: Border.all(
                color: theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(
                  Icons.center_focus_strong_rounded,
                  size: 14.5,
                  color: theme.accent,
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    '一键居中复位',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textPrimary,
                      fontSize: 11.8,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final Widget magneticSwitchTile = Semantics(
        button: true,
        toggled: _magneticGuidesEnabled,
        label: '磁吸参考线',
        child: GestureDetector(
          key: const Key('collage_magnetic_guides_switch'),
          behavior: HitTestBehavior.opaque,
          onTap: _toggleMagneticGuides,
          child: Container(
            constraints: const BoxConstraints(minHeight: 38),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              color: theme.surfaceSecondary.withValues(alpha: 0.56),
              border: Border.all(
                color: theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
            ),
            child: Row(
              mainAxisSize: compactInline ? MainAxisSize.min : MainAxisSize.max,
              children: <Widget>[
                if (compactInline)
                  Text(
                    '磁吸参考线',
                    maxLines: 1,
                    softWrap: false,
                    style: ThemeTypography.metaStyle(
                      color: theme.textPrimary,
                      fontSize: 11.8,
                      fontWeight: FontWeight.w500,
                    ),
                  )
                else
                  Expanded(
                    child: Text(
                      '磁吸参考线',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: theme.textPrimary,
                        fontSize: 11.8,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                const SizedBox(width: 8),
                AnimatedContainer(
                  duration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 160),
                  curve: Curves.easeOutCubic,
                  width: 38,
                  height: 22,
                  padding: const EdgeInsets.all(2.5),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: _magneticGuidesEnabled
                        ? theme.controlActiveBg
                        : theme.dividerColor,
                  ),
                  child: AnimatedAlign(
                    duration: reduceMotion
                        ? Duration.zero
                        : const Duration(milliseconds: 160),
                    curve: Curves.easeOutCubic,
                    alignment: _magneticGuidesEnabled
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    child: Container(
                      width: 17,
                      height: 17,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _magneticGuidesEnabled
                            ? theme.controlActiveFg
                            : theme.paperFrameBg,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      return MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.25,
        child: Column(
          key: const Key('collage_tablet_bbox_inspector'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '画幅比例与构图',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 168),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: theme.surfaceSecondary,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: statusHintBadge,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (compactInline)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  for (final preset in BoundingBoxAspectPreset.quickOptions)
                    SizedBox(width: 68, child: buildRatioBtn(preset)),
                  resetCenterBtn,
                  magneticSwitchTile,
                ],
              )
            else ...<Widget>[
              Row(
                children: <Widget>[
                  for (
                    int i = 0;
                    i < BoundingBoxAspectPreset.quickOptions.length;
                    i++
                  ) ...<Widget>[
                    if (i > 0) const SizedBox(width: 7),
                    Expanded(
                      child: buildRatioBtn(
                        BoundingBoxAspectPreset.quickOptions[i],
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 8),
              resetCenterBtn,
              const SizedBox(height: 8),
              magneticSwitchTile,
            ],
          ],
        ),
      );
    }

    Widget buildSplitControlScrollContent({required bool includeExportsInside}) {
      return clampResponsiveTextScale(
        context: context,
        maxScale: 1.25,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              '版式与模板',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: theme.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            buildTemplateSelector(wrapLayout: true),
            if (isTabletDevice) ...<Widget>[
              const SizedBox(height: 14),
              buildTabletCompositionQuickBar(compactInline: false),
            ],
            if (_config.template ==
                CollageTemplateKind.remoteOldPhotoComposite) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                '画面融合参数',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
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
                Expanded(
                  child: Text(
                    '相纸底色与文字',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  flex: 0,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: theme.surfaceSecondary,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      _config.themeId.label,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: theme.accent,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ),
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
        ),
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
      child: PopScope(
        canPop: !_exporting,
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
                          enabled: !_exporting,
                          onTap: () {
                            if (_exporting) return;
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
                                  final Widget splitCanvasBody = ConstrainedBox(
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
                                          maxWidth: isTabletDevice
                                              ? math.min(
                                                  math.max(0.0, availW - 40.0),
                                                  designCanvasW + 44.0,
                                                )
                                              : designCanvasW,
                                        ),
                                        child: wrapTabletBoundingBox(
                                          wrapExportableCanvas(
                                            _buildTemplateCanvas(
                                              context,
                                              theme: theme,
                                              photos: activePhotos,
                                              isTabletDevice: isTabletDevice,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                  final Widget splitCanvasScroll =
                                      ValueListenableBuilder<bool>(
                                        valueListenable:
                                            _bboxDragLockedNotifier,
                                        child: splitCanvasBody,
                                        builder: (context, dragLocked, child) {
                                          return SingleChildScrollView(
                                            key: const PageStorageKey<String>(
                                              'collage_canvas_scroll',
                                            ),
                                            physics: dragLocked
                                                ? const NeverScrollableScrollPhysics()
                                                : const BouncingScrollPhysics(
                                                    parent:
                                                        AlwaysScrollableScrollPhysics(),
                                                  ),
                                            padding: isTabletDevice
                                                ? const EdgeInsets.symmetric(
                                                    horizontal: 20,
                                                    vertical: 8,
                                                  )
                                                : const EdgeInsets.symmetric(
                                                    horizontal: 20,
                                                    vertical: 14,
                                                  ),
                                            child: child,
                                          );
                                        },
                                      );
                                  if (!isTabletDevice) {
                                    return splitCanvasScroll;
                                  }
                                  return GestureDetector(
                                    key: const Key(
                                      'collage_bbox_dismiss_surface',
                                    ),
                                    behavior: HitTestBehavior.translucent,
                                    onTap: hasValidSelection
                                        ? _clearSelectedSlot
                                        : null,
                                    child: splitCanvasScroll,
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
                            if (isTabletPortrait) ...<Widget>[
                              buildTabletCompositionQuickBar(
                                compactInline: true,
                              ),
                              const SizedBox(height: 10),
                            ],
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
    required bool isTabletDevice,
  }) {
    switch (_config.template) {
      case CollageTemplateKind.editorialSpread:
        return _buildEditorialSpreadCanvas(
          context,
          theme,
          photos,
          isTabletDevice: isTabletDevice,
        );
      case CollageTemplateKind.filmRoll35mm:
        return _buildFilmRollCanvas(
          context,
          theme,
          photos,
          isTabletDevice: isTabletDevice,
        );
      case CollageTemplateKind.polaroidDesk:
        return _buildPolaroidDeskCanvas(
          context,
          theme,
          photos,
          isTabletDevice: isTabletDevice,
        );
      case CollageTemplateKind.remoteOldPhotoComposite:
        return _buildRemoteCompositeCanvas(
          context,
          theme,
          photos,
          isTabletDevice: isTabletDevice,
        );
    }
  }

  /// 模板 1：极简杂志双联 / 三联刊（纯实底画布，供外层展示卡与导出共享零缺角）
  Widget _buildEditorialSpreadCanvas(
    BuildContext context,
    AdaptivePhotoTheme theme,
    List<LibraryPhotoEntry> photos, {
    required bool isTabletDevice,
  }) {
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
                    aspectRatio: _slotAspectFor(
                      isTabletDevice: isTabletDevice,
                      defaultRatio: 0.78,
                    ),
                    child: _buildCanvasImage(
                      photos[0].photo,
                      slotIndex: 0,
                      theme: theme,
                      screenWidth: screenWidth * 0.5,
                      dpr: dpr,
                      radius: 8,
                      isTabletDevice: isTabletDevice,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: AspectRatio(
                    aspectRatio: _slotAspectFor(
                      isTabletDevice: isTabletDevice,
                      defaultRatio: 0.78,
                    ),
                    child: _buildCanvasImage(
                      photos[1].photo,
                      slotIndex: 1,
                      theme: theme,
                      screenWidth: screenWidth * 0.5,
                      dpr: dpr,
                      radius: 8,
                      isTabletDevice: isTabletDevice,
                    ),
                  ),
                ),
              ],
            )
          else ...<Widget>[
            AspectRatio(
              aspectRatio: _slotAspectFor(
                isTabletDevice: isTabletDevice,
                defaultRatio: 1.48,
              ),
              child: _buildCanvasImage(
                photos[0].photo,
                slotIndex: 0,
                theme: theme,
                screenWidth: screenWidth,
                dpr: dpr,
                radius: 8,
                isTabletDevice: isTabletDevice,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: AspectRatio(
                    aspectRatio: _slotAspectFor(
                      isTabletDevice: isTabletDevice,
                      defaultRatio: 1.0,
                    ),
                    child: _buildCanvasImage(
                      photos[1].photo,
                      slotIndex: 1,
                      theme: theme,
                      screenWidth: screenWidth * 0.5,
                      dpr: dpr,
                      radius: 8,
                      isTabletDevice: isTabletDevice,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: AspectRatio(
                    aspectRatio: _slotAspectFor(
                      isTabletDevice: isTabletDevice,
                      defaultRatio: 1.0,
                    ),
                    child: _buildCanvasImage(
                      photos[2].photo,
                      slotIndex: 2,
                      theme: theme,
                      screenWidth: screenWidth * 0.5,
                      dpr: dpr,
                      radius: 8,
                      isTabletDevice: isTabletDevice,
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
    List<LibraryPhotoEntry> photos, {
    required bool isTabletDevice,
  }) {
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
                    aspectRatio: _slotAspectFor(
                      isTabletDevice: isTabletDevice,
                      defaultRatio: 1.56,
                    ),
                    child: _buildCanvasImage(
                      photos[i].photo,
                      slotIndex: i,
                      theme: theme,
                      screenWidth: screenWidth,
                      dpr: dpr,
                      radius: 6,
                      isTabletDevice: isTabletDevice,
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
    List<LibraryPhotoEntry> photos, {
    required bool isTabletDevice,
  }) {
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
                aspectRatio: _slotAspectFor(
                  isTabletDevice: isTabletDevice,
                  defaultRatio: 0.96,
                ),
                child: _buildCanvasImage(
                  entry.photo,
                  slotIndex: idx,
                  theme: theme,
                  screenWidth: screenWidth * 0.5,
                  dpr: dpr,
                  radius: 5,
                  isTabletDevice: isTabletDevice,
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
            if (photos.length >= 4)
              Row(
                children: <Widget>[
                  Expanded(child: buildPolaroid(2)),
                  const SizedBox(width: 12),
                  Expanded(child: buildPolaroid(3)),
                ],
              )
            else
              LayoutBuilder(
                builder: (context, constraints) {
                  final double cardW = math.max(
                    0.0,
                    (constraints.maxWidth - 12.0) * 0.5,
                  );
                  return Center(
                    child: SizedBox(
                      key: const Key('collage_polaroid_third_centered'),
                      width: cardW,
                      child: buildPolaroid(2),
                    ),
                  );
                },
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
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 132),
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
    List<LibraryPhotoEntry> photos, {
    required bool isTabletDevice,
  }) {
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
      required Size slotSize,
    }) {
      final bool draggingThis =
          isLeft ? _remoteDraggingLeft : _remoteDraggingRight;
      final bool hideInlineGuide =
          isTabletDevice && _selectedSlotIndex == slotIndex;
      final Widget photoImage = Image(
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
        errorBuilder: (_, _, _) => ColoredBox(color: theme.surfaceSecondary),
      );
      return RepaintBoundary(
        child: ValueListenableBuilder<CollageSlotTransform>(
          valueListenable: _transformNotifierForPhoto(photo.id),
          child: photoImage,
          builder: (context, slotTransform, cachedPhoto) {
            final double slotScale = slotTransform.scale;
            final Offset maxPx = CollageSlotTransform.maxPanPixelsForSlot(
              scale: slotScale,
              slotSize: slotSize,
            );
            final double clampedDxPx = (offsetX * scaleFactor).clamp(
              -maxPx.dx,
              maxPx.dx,
            );
            final double clampedDyPx = (offsetY * scaleFactor).clamp(
              -maxPx.dy,
              maxPx.dy,
            );
            return ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  Transform.translate(
                    offset: Offset(clampedDxPx, clampedDyPx),
                    child: Transform.scale(
                      scale: slotScale,
                      child: cachedPhoto,
                    ),
                  ),
                  if (!_exporting &&
                      !hideInlineGuide &&
                      draggingThis &&
                      _remoteSnapX)
                    IgnorePointer(
                      child: Center(
                        child: Container(
                          key: ValueKey<String>(
                            'collage_remote_snap_v_$slotIndex',
                          ),
                          width: 0.9,
                          color: theme.accent.withValues(alpha: 0.85),
                        ),
                      ),
                    ),
                  if (!_exporting &&
                      !hideInlineGuide &&
                      draggingThis &&
                      _remoteSnapY)
                    IgnorePointer(
                      child: Center(
                        child: Container(
                          key: ValueKey<String>(
                            'collage_remote_snap_h_$slotIndex',
                          ),
                          height: 0.9,
                          color: theme.accent.withValues(alpha: 0.85),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      );
    }

    void handleRemotePanDelta({
      required bool isLeft,
      required PhotoItem photo,
      required Offset delta,
      required double scaleFactor,
      required Size slotSize,
    }) {
      final double slotScale = _transformForPhoto(photo.id).scale;
      final Offset maxPx = CollageSlotTransform.maxPanPixelsForSlot(
        scale: slotScale,
        slotSize: slotSize,
      );
      final double safeFactor = scaleFactor > 0.2 ? scaleFactor : 1.0;
      if (maxPx == Offset.zero) {
        // 未放大态物理锁死 0 偏移，绝不拖出画框裂缝
        final double curX = isLeft ? _config.leftOffsetX : _config.rightOffsetX;
        final double curY = isLeft ? _config.leftOffsetY : _config.rightOffsetY;
        if (curX != 0.0 || curY != 0.0) {
          setState(() {
            _config = isLeft
                ? _config.copyWith(leftOffsetX: 0.0, leftOffsetY: 0.0)
                : _config.copyWith(rightOffsetX: 0.0, rightOffsetY: 0.0);
          });
        }
        return;
      }
      final double maxNormX = maxPx.dx / safeFactor;
      final double maxNormY = maxPx.dy / safeFactor;
      final double curX = isLeft ? _config.leftOffsetX : _config.rightOffsetX;
      final double curY = isLeft ? _config.leftOffsetY : _config.rightOffsetY;
      final Offset raw = Offset(
        curX + delta.dx / safeFactor,
        curY + delta.dy / safeFactor,
      );
      final bool allowSnap = !isTabletDevice || _magneticGuidesEnabled;
      final snapped = allowSnap
          ? CollageSlotTransform.applyMagneticSnap(
              raw,
              maxOffsetX: maxNormX,
              maxOffsetY: maxNormY,
            )
          : (
              offset: Offset(
                raw.dx.clamp(-maxNormX, maxNormX),
                raw.dy.clamp(-maxNormY, maxNormY),
              ),
              snappedX: false,
              snappedY: false,
            );
      if ((snapped.snappedX && !_remoteSnapX) ||
          (snapped.snappedY && !_remoteSnapY)) {
        V3HapticsBridge.trigger('light_tap');
      }
      setState(() {
        _remoteSnapX = snapped.snappedX;
        _remoteSnapY = snapped.snappedY;
        if (isTabletDevice) {
          _activeSlotInteracting = true;
          _activeSlotSnappedX = snapped.snappedX;
          _activeSlotSnappedY = snapped.snappedY;
        }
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

    void handleRemoteScaleUpdate({
      required bool isLeft,
      required PhotoItem photo,
      required double nextScale,
      required double scaleFactor,
      required Size slotSize,
    }) {
      final double clampedScale = nextScale.clamp(
        CollageSlotTransform.minScale,
        CollageSlotTransform.maxScale,
      );
      final double curX = isLeft ? _config.leftOffsetX : _config.rightOffsetX;
      final double curY = isLeft ? _config.leftOffsetY : _config.rightOffsetY;
      final Offset clampedOffset = CollageSlotTransform.clampNormalizedOffset(
        offset: Offset(curX, curY),
        scale: clampedScale,
        slotSize: slotSize,
        scaleFactor: scaleFactor,
      );
      _updateSlotTransform(
        photo.id,
        CollageSlotTransform(scale: clampedScale, offset: Offset.zero),
      );
      if ((clampedOffset.dx - curX).abs() > 1e-4 ||
          (clampedOffset.dy - curY).abs() > 1e-4) {
        setState(() {
          _config = isLeft
              ? _config.copyWith(
                  leftOffsetX: clampedOffset.dx,
                  leftOffsetY: clampedOffset.dy,
                )
              : _config.copyWith(
                  rightOffsetX: clampedOffset.dx,
                  rightOffsetY: clampedOffset.dy,
                );
        });
      }
    }

    void endRemoteDrag({
      required bool isLeft,
      required PhotoItem photo,
      required double scaleFactor,
      required Size slotSize,
    }) {
      final double curScale = _transformForPhoto(photo.id).scale;
      if (curScale < CollageSlotTransform.snapBackScaleThreshold) {
        _updateSlotTransform(photo.id, CollageSlotTransform.identity);
        setState(() {
          _config = isLeft
              ? _config.copyWith(leftOffsetX: 0.0, leftOffsetY: 0.0)
              : _config.copyWith(rightOffsetX: 0.0, rightOffsetY: 0.0);
        });
      }
      setState(() {
        _remoteDraggingLeft = false;
        _remoteDraggingRight = false;
        _remoteSnapX = false;
        _remoteSnapY = false;
        if (isTabletDevice) {
          _activeSlotInteracting = false;
          _activeSlotSnappedX = false;
          _activeSlotSnappedY = false;
        }
      });
    }

    Widget buildDraggableHalf({
      required int slotIndex,
      required PhotoItem photo,
      required double offsetX,
      required double offsetY,
      required bool isLeft,
      required double scaleFactor,
      required Size slotSize,
    }) {
      final double slotScale = _transformForPhoto(photo.id).scale;
      double startScale = slotScale;
      Offset? lastFocal;
      bool usedMultiTouch = false;
      bool scaleUnlocked = false;
      bool panUnlocked = false;
      Offset panOrigin = Offset.zero;

      final Widget photoPlaneChild = buildPhotoPlane(
        slotIndex: slotIndex,
        photo: photo,
        offsetX: offsetX,
        offsetY: offsetY,
        isLeft: isLeft,
        scaleFactor: scaleFactor,
        slotSize: slotSize,
      );
      final Widget half = ValueListenableBuilder<CollageSlotTransform>(
        valueListenable: _transformNotifierForPhoto(photo.id),
        child: photoPlaneChild,
        builder: (context, slotTransform, child) {
          return RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            gestures: <Type, GestureRecognizerFactory>{
              if (isTabletDevice)
                TapGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                      () => TapGestureRecognizer(debugOwner: this),
                      (instance) {
                        instance.onTap = () => _selectSlot(slotIndex);
                      },
                    ),
              _CollageSlotScaleGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                    _CollageSlotScaleGestureRecognizer
                  >(
                    () => _CollageSlotScaleGestureRecognizer(debugOwner: this),
                    (instance) {
                      instance
                        ..allowSingleFingerPan = slotTransform.scale > 1.01
                        ..onStart = (details) {
                          startScale = _transformForPhoto(photo.id).scale;
                          lastFocal = details.localFocalPoint;
                          panOrigin = details.localFocalPoint;
                          usedMultiTouch = details.pointerCount >= 2;
                          scaleUnlocked = false;
                          panUnlocked = false;
                          setState(() {
                            _remoteDraggingLeft = isLeft;
                            _remoteDraggingRight = !isLeft;
                          });
                        }
                        ..onUpdate = (details) {
                          if (details.pointerCount >= 2) {
                            usedMultiTouch = true;
                          }
                          if (!usedMultiTouch && startScale <= 1.005) {
                            return;
                          }
                          if (details.pointerCount >= 2) {
                            final double scaleDiff = details.scale - 1.0;
                            if (!scaleUnlocked &&
                                scaleDiff.abs() >=
                                    CollageSlotTransform.pinchScaleDeadZone) {
                              scaleUnlocked = true;
                            }
                            if (scaleUnlocked) {
                              final double adjusted = scaleDiff > 0
                                  ? math.max(
                                      0.0,
                                      scaleDiff -
                                          CollageSlotTransform
                                              .pinchScaleDeadZone,
                                    )
                                  : math.min(
                                      0.0,
                                      scaleDiff +
                                          CollageSlotTransform
                                              .pinchScaleDeadZone,
                                    );
                              handleRemoteScaleUpdate(
                                isLeft: isLeft,
                                photo: photo,
                                nextScale: startScale * (1.0 + adjusted),
                                scaleFactor: scaleFactor,
                                slotSize: slotSize,
                              );
                            }
                          }
                          final Offset curFocal = details.localFocalPoint;
                          final Offset prevFocal = lastFocal ?? curFocal;
                          if (!panUnlocked) {
                            if ((curFocal - panOrigin).distance <
                                CollageSlotTransform.singleFingerPanDeadZone) {
                              return;
                            }
                            panUnlocked = true;
                            lastFocal = curFocal;
                            return;
                          }
                          lastFocal = curFocal;
                          handleRemotePanDelta(
                            isLeft: isLeft,
                            photo: photo,
                            delta: curFocal - prevFocal,
                            scaleFactor: scaleFactor,
                            slotSize: slotSize,
                          );
                        }
                        ..onEnd = (_) => endRemoteDrag(
                          isLeft: isLeft,
                          photo: photo,
                          scaleFactor: scaleFactor,
                          slotSize: slotSize,
                        );
                    },
                  ),
            },
            child: child,
          );
        },
      );
      if (!isTabletDevice) return half;
      return KeyedSubtree(key: _anchorKeyForSlot(slotIndex), child: half);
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
              aspectRatio: _slotAspectFor(
                isTabletDevice: isTabletDevice,
                defaultRatio: 1.08,
                isDualSideBySide: true,
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final double fullW = constraints.maxWidth;
                  final double fullH = constraints.maxHeight;
                  final double halfW = fullW * 0.5;
                  final double scaleFactor = (halfW / 180.0).clamp(0.45, 2.2);
                  final Size fullSize = Size(fullW, fullH);
                  final Size halfSize = Size(halfW, fullH);
                  if (isFeather) {
                    // 顶层单一手势分发：左半双指/放大后拖左图，右半双指/放大后拖右图，未放大单指礼让滚动绝不露白
                    bool hitLeft = true;
                    double startScale = 1.0;
                    Offset? lastFocal;
                    Offset panOrigin = Offset.zero;
                    bool usedMultiTouch = false;
                    bool scaleUnlocked = false;
                    bool panUnlocked = false;

                    final Widget featherPlanes = Stack(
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
                            slotSize: fullSize,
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
                              slotSize: fullSize,
                            ),
                          ),
                        ),
                      ],
                    );

                    final Widget featherSurface =
                        ValueListenableBuilder<CollageSlotTransform>(
                          valueListenable: _transformNotifierForPhoto(
                            left.photo.id,
                          ),
                          child: featherPlanes,
                          builder: (context, leftTransform, planesChild) {
                            return ValueListenableBuilder<CollageSlotTransform>(
                              valueListenable: _transformNotifierForPhoto(
                                right.photo.id,
                              ),
                              child: planesChild,
                              builder: (context, rightTransform, cachedPlanes) {
                                final bool anyZoomed =
                                    leftTransform.scale > 1.01 ||
                                    rightTransform.scale > 1.01;
                                return RawGestureDetector(
                                  key: const Key('collage_feather_pan_surface'),
                                  behavior: HitTestBehavior.opaque,
                                  gestures: <Type, GestureRecognizerFactory>{
                                    if (isTabletDevice)
                                      TapGestureRecognizer:
                                          GestureRecognizerFactoryWithHandlers<
                                            TapGestureRecognizer
                                          >(
                                            () => TapGestureRecognizer(
                                              debugOwner: this,
                                            ),
                                            (instance) {
                                              instance.onTapUp = (details) {
                                                _selectSlot(
                                                  details.localPosition.dx <
                                                          halfW
                                                      ? 0
                                                      : 1,
                                                );
                                              };
                                            },
                                          ),
                                    _CollageSlotScaleGestureRecognizer:
                                        GestureRecognizerFactoryWithHandlers<
                                          _CollageSlotScaleGestureRecognizer
                                        >(
                                          () =>
                                              _CollageSlotScaleGestureRecognizer(
                                                debugOwner: this,
                                              ),
                                          (instance) {
                                            instance
                                              ..allowSingleFingerPan = anyZoomed
                                              ..onStart = (details) {
                                                hitLeft =
                                                    details.localFocalPoint.dx <
                                                    halfW;
                                                final PhotoItem activePhoto =
                                                    hitLeft
                                                    ? left.photo
                                                    : right.photo;
                                                startScale = _transformForPhoto(
                                                  activePhoto.id,
                                                ).scale;
                                                lastFocal =
                                                    details.localFocalPoint;
                                                panOrigin =
                                                    details.localFocalPoint;
                                                usedMultiTouch =
                                                    details.pointerCount >= 2;
                                                scaleUnlocked = false;
                                                panUnlocked = false;
                                                setState(() {
                                                  _remoteDraggingLeft = hitLeft;
                                                  _remoteDraggingRight =
                                                      !hitLeft;
                                                });
                                              }
                                              ..onUpdate = (details) {
                                                if (details.pointerCount >= 2) {
                                                  usedMultiTouch = true;
                                                }
                                                if (!usedMultiTouch &&
                                                    startScale <= 1.005) {
                                                  return;
                                                }
                                                final PhotoItem activePhoto =
                                                    hitLeft
                                                    ? left.photo
                                                    : right.photo;
                                                if (details.pointerCount >= 2) {
                                                  final double scaleDiff =
                                                      details.scale - 1.0;
                                                  if (!scaleUnlocked &&
                                                      scaleDiff.abs() >=
                                                          CollageSlotTransform
                                                              .pinchScaleDeadZone) {
                                                    scaleUnlocked = true;
                                                  }
                                                  if (scaleUnlocked) {
                                                    final double adjusted =
                                                        scaleDiff > 0
                                                        ? math.max(
                                                            0.0,
                                                            scaleDiff -
                                                                CollageSlotTransform
                                                                    .pinchScaleDeadZone,
                                                          )
                                                        : math.min(
                                                            0.0,
                                                            scaleDiff +
                                                                CollageSlotTransform
                                                                    .pinchScaleDeadZone,
                                                          );
                                                    handleRemoteScaleUpdate(
                                                      isLeft: hitLeft,
                                                      photo: activePhoto,
                                                      nextScale:
                                                          startScale *
                                                          (1.0 + adjusted),
                                                      scaleFactor: scaleFactor,
                                                      slotSize: fullSize,
                                                    );
                                                  }
                                                }
                                                final Offset curFocal =
                                                    details.localFocalPoint;
                                                final Offset prevFocal =
                                                    lastFocal ?? curFocal;
                                                if (!panUnlocked) {
                                                  if ((curFocal - panOrigin)
                                                          .distance <
                                                      CollageSlotTransform
                                                          .singleFingerPanDeadZone) {
                                                    return;
                                                  }
                                                  panUnlocked = true;
                                                  lastFocal = curFocal;
                                                  return;
                                                }
                                                lastFocal = curFocal;
                                                handleRemotePanDelta(
                                                  isLeft: hitLeft,
                                                  photo: activePhoto,
                                                  delta: curFocal - prevFocal,
                                                  scaleFactor: scaleFactor,
                                                  slotSize: fullSize,
                                                );
                                              }
                                              ..onEnd = (_) => endRemoteDrag(
                                                isLeft: hitLeft,
                                                photo: hitLeft
                                                    ? left.photo
                                                    : right.photo,
                                                scaleFactor: scaleFactor,
                                                slotSize: fullSize,
                                              );
                                          },
                                        ),
                                  },
                                  child: cachedPlanes,
                                );
                              },
                            );
                          },
                        );
                    if (!isTabletDevice) return featherSurface;
                    return KeyedSubtree(
                      key: _anchorKeyForSlot(_selectedSlotIndex == 1 ? 1 : 0),
                      child: featherSurface,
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
                          slotSize: halfSize,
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
                          slotSize: halfSize,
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
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 144),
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
    required bool isTabletDevice,
  }) {
    final Widget slot = _InteractiveCollageSlot(
      key: ValueKey<String>('collage_slot_$slotIndex'),
      slotIndex: slotIndex,
      photo: photo,
      theme: theme,
      screenWidth: screenWidth,
      dpr: dpr,
      radius: radius,
      transformListenable: _transformNotifierForPhoto(photo.id),
      exporting: _exporting,
      tabletBboxEnabled: isTabletDevice,
      isSelected: isTabletDevice && _selectedSlotIndex == slotIndex,
      magneticGuidesEnabled: !isTabletDevice || _magneticGuidesEnabled,
      onSelectSlot: isTabletDevice ? () => _selectSlot(slotIndex) : null,
      onInteractionSnapChanged: isTabletDevice
          ? (interacting, snapX, snapY) => _handleSlotInteractionSnapChanged(
              slotIndex,
              interacting,
              snapX,
              snapY,
            )
          : null,
      onTransformChanged: (next) => _updateSlotTransform(photo.id, next),
      onSwapWithSlot: (fromIndex) => _swapPhotoSlots(fromIndex, slotIndex),
    );
    if (!isTabletDevice) return slot;
    return KeyedSubtree(key: _anchorKeyForSlot(slotIndex), child: slot);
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
    required this.transformListenable,
    required this.exporting,
    required this.onTransformChanged,
    required this.onSwapWithSlot,
    this.tabletBboxEnabled = false,
    this.isSelected = false,
    this.magneticGuidesEnabled = true,
    this.onSelectSlot,
    this.onInteractionSnapChanged,
  });

  final int slotIndex;
  final PhotoItem photo;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final double radius;
  final ValueListenable<CollageSlotTransform> transformListenable;
  final bool exporting;
  final ValueChanged<CollageSlotTransform> onTransformChanged;
  final ValueChanged<int> onSwapWithSlot;
  final bool tabletBboxEnabled;
  final bool isSelected;
  final bool magneticGuidesEnabled;
  final VoidCallback? onSelectSlot;
  final void Function(bool interacting, bool snappedX, bool snappedY)?
  onInteractionSnapChanged;

  @override
  State<_InteractiveCollageSlot> createState() =>
      _InteractiveCollageSlotState();
}

class _InteractiveCollageSlotState extends State<_InteractiveCollageSlot>
    with SingleTickerProviderStateMixin {
  double _startScale = 1.0;
  Offset _startOffset = Offset.zero;
  Offset _startFocal = Offset.zero;
  Offset _panAnchorFocal = Offset.zero;
  bool _isInteracting = false;
  bool _snappedX = false;
  bool _snappedY = false;
  bool _gestureUsedMultiTouch = false;
  bool _scaleUnlocked = false;
  bool _panUnlocked = false;
  final Set<int> _activePointers = <int>{};
  DateTime? _lastTabletTapAt;

  late final AnimationController _reboundCtrl;
  CollageSlotTransform _reboundFrom = CollageSlotTransform.identity;
  CollageSlotTransform _reboundTo = CollageSlotTransform.identity;

  @override
  void initState() {
    super.initState();
    _reboundCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    )..addListener(_onReboundTick);
  }

  @override
  void dispose() {
    _reboundCtrl.removeListener(_onReboundTick);
    _reboundCtrl.dispose();
    super.dispose();
  }

  void _onReboundTick() {
    if (!mounted) return;
    final double t = Curves.easeOutCubic.transform(
      _reboundCtrl.value.clamp(0.0, 1.0),
    );
    final double nextScale =
        ui.lerpDouble(_reboundFrom.scale, _reboundTo.scale, t) ??
        _reboundTo.scale;
    final Offset nextOffset =
        Offset.lerp(_reboundFrom.offset, _reboundTo.offset, t) ??
        _reboundTo.offset;
    widget.onTransformChanged(
      CollageSlotTransform(scale: nextScale, offset: nextOffset),
    );
  }

  void _triggerLightRebound({
    required CollageSlotTransform from,
    required CollageSlotTransform to,
  }) {
    final bool sameScale = (from.scale - to.scale).abs() < 0.002;
    final bool sameOffset = (from.offset - to.offset).distance < 0.4;
    if (sameScale && sameOffset) return;
    if (AppMotion.reduceMotionOf(context)) {
      _reboundCtrl.stop();
      widget.onTransformChanged(to);
      return;
    }
    _reboundFrom = from;
    _reboundTo = to;
    _reboundCtrl.forward(from: 0.0);
  }

  void _handleTabletSlotTap(CollageSlotTransform transform) {
    final DateTime now = DateTime.now();
    final DateTime? prev = _lastTabletTapAt;
    _lastTabletTapAt = now;
    if (prev != null &&
        now.difference(prev) <= const Duration(milliseconds: 280)) {
      _lastTabletTapAt = null;
      if (!transform.isIdentity) {
        V3HapticsBridge.trigger('light_tap');
        _triggerLightRebound(
          from: transform,
          to: CollageSlotTransform.identity,
        );
      }
      widget.onSelectSlot?.call();
      return;
    }
    widget.onSelectSlot?.call();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final photo = widget.photo;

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

    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final double slotW = constraints.maxWidth.isFinite &&
                  constraints.maxWidth > 0.0
              ? constraints.maxWidth
              : 240.0;
          final double slotH = constraints.maxHeight.isFinite &&
                  constraints.maxHeight > 0.0
              ? constraints.maxHeight
              : 240.0;
          final Size slotSize = Size(slotW, slotH);
          final double refSide = math.min(slotW, slotH).clamp(80.0, 600.0);
          final double scaleFactor = (refSide / 240.0).clamp(0.4, 2.5);

          return ValueListenableBuilder<CollageSlotTransform>(
            valueListenable: widget.transformListenable,
            child: imageWidget,
            builder: (context, transform, cachedImage) {
              // 渲染兜底防线：严格按当前槽位尺寸与倍率钳制偏移像素，未放大（s <= 1.001）物理 0 露白
              final Offset maxPx = CollageSlotTransform.maxPanPixelsForSlot(
                scale: transform.scale,
                slotSize: slotSize,
              );
              final double renderDx = (transform.offset.dx * scaleFactor).clamp(
                -maxPx.dx,
                maxPx.dx,
              );
              final double renderDy = (transform.offset.dy * scaleFactor).clamp(
                -maxPx.dy,
                maxPx.dy,
              );

              final Widget transformedContent = ClipRRect(
                borderRadius: BorderRadius.circular(widget.radius),
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    Transform.translate(
                      offset: Offset(renderDx, renderDy),
                      child: Transform.scale(
                        scale: transform.scale,
                        child: cachedImage,
                      ),
                    ),
                    if (!widget.exporting &&
                        !(widget.tabletBboxEnabled && widget.isSelected) &&
                        _isInteracting &&
                        _snappedX)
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
                    if (!widget.exporting &&
                        !(widget.tabletBboxEnabled && widget.isSelected) &&
                        _isInteracting &&
                        _snappedY)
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

              return Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: (event) {
                  final bool wasMulti = _activePointers.length >= 2;
                  _activePointers.add(event.pointer);
                  if (!wasMulti && _activePointers.length >= 2 && mounted) {
                    setState(() {});
                  }
                },
                onPointerUp: (event) {
                  final bool wasMulti = _activePointers.length >= 2;
                  _activePointers.remove(event.pointer);
                  if (wasMulti && _activePointers.length < 2 && mounted) {
                    setState(() {});
                  }
                },
                onPointerCancel: (event) {
                  final bool wasMulti = _activePointers.length >= 2;
                  _activePointers.remove(event.pointer);
                  if (wasMulti && _activePointers.length < 2 && mounted) {
                    setState(() {});
                  }
                },
                child: DragTarget<int>(
                  onWillAcceptWithDetails: (details) =>
                      details.data != widget.slotIndex,
                  onAcceptWithDetails: (details) =>
                      widget.onSwapWithSlot(details.data),
                  builder: (context, candidateData, rejectedData) {
                    final bool isDropHovering = candidateData.isNotEmpty;
                    return LongPressDraggable<int>(
                      data: widget.slotIndex,
                      delay: const Duration(milliseconds: 480),
                      maxSimultaneousDrags: _activePointers.length >= 2 ? 0 : 1,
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
                              border: Border.all(
                                color: theme.accent,
                                width: 1.8,
                              ),
                              boxShadow: theme.opticalCardShadows(
                                elevation: 1.4,
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: cachedImage,
                          ),
                        ),
                      ),
                      childWhenDragging: Opacity(
                        opacity: 0.42,
                        child: transformedContent,
                      ),
                      child: RawGestureDetector(
                        behavior: HitTestBehavior.opaque,
                        gestures: <Type, GestureRecognizerFactory>{
                          if (widget.tabletBboxEnabled)
                            TapGestureRecognizer:
                                GestureRecognizerFactoryWithHandlers<
                                  TapGestureRecognizer
                                >(
                                  () => TapGestureRecognizer(debugOwner: this),
                                  (instance) {
                                    instance.onTap = () => _handleTabletSlotTap(
                                      widget.transformListenable.value,
                                    );
                                  },
                                )
                          else
                            DoubleTapGestureRecognizer:
                                GestureRecognizerFactoryWithHandlers<
                                  DoubleTapGestureRecognizer
                                >(
                                  () => DoubleTapGestureRecognizer(
                                    debugOwner: this,
                                  ),
                                  (instance) {
                                    instance.onDoubleTap = () {
                                      final curTransform =
                                          widget.transformListenable.value;
                                      if (!curTransform.isIdentity) {
                                        V3HapticsBridge.trigger('light_tap');
                                        _triggerLightRebound(
                                          from: curTransform,
                                          to: CollageSlotTransform.identity,
                                        );
                                      }
                                    };
                                  },
                                ),
                          _CollageSlotScaleGestureRecognizer:
                              GestureRecognizerFactoryWithHandlers<
                                _CollageSlotScaleGestureRecognizer
                              >(
                                () => _CollageSlotScaleGestureRecognizer(
                                  debugOwner: this,
                                ),
                                (instance) {
                                  instance
                                    ..allowSingleFingerPan =
                                        transform.scale > 1.01
                                    ..onStart = (details) {
                                      _reboundCtrl.stop();
                                      final curTransform =
                                          widget.transformListenable.value;
                                      _startScale = curTransform.scale;
                                      _startOffset = curTransform.offset;
                                      _startFocal = details.localFocalPoint;
                                      _panAnchorFocal = details.localFocalPoint;
                                      _gestureUsedMultiTouch =
                                          details.pointerCount >= 2;
                                      _scaleUnlocked = false;
                                      _panUnlocked = false;
                                      if (_gestureUsedMultiTouch ||
                                          _startScale > 1.01) {
                                        if (!_isInteracting) {
                                          setState(() => _isInteracting = true);
                                        }
                                        widget.onInteractionSnapChanged?.call(
                                          true,
                                          _snappedX,
                                          _snappedY,
                                        );
                                      }
                                    }
                                    ..onUpdate = (details) {
                                      if (details.pointerCount >= 2) {
                                        _gestureUsedMultiTouch = true;
                                      }
                                      // 绝对守卫：未放大态仅双指可驱动变换，单指 100% 不改写偏移与缩放
                                      if (!_gestureUsedMultiTouch &&
                                          _startScale <= 1.005) {
                                        return;
                                      }
                                      double effectiveGestureScale = 1.0;
                                      if (details.pointerCount >= 2) {
                                        final double scaleDiff =
                                            details.scale - 1.0;
                                        if (!_scaleUnlocked &&
                                            scaleDiff.abs() >=
                                                CollageSlotTransform
                                                    .pinchScaleDeadZone) {
                                          _scaleUnlocked = true;
                                        }
                                        if (_scaleUnlocked) {
                                          final double adjustedDiff =
                                              scaleDiff > 0
                                              ? math.max(
                                                  0.0,
                                                  scaleDiff -
                                                      CollageSlotTransform
                                                          .pinchScaleDeadZone,
                                                )
                                              : math.min(
                                                  0.0,
                                                  scaleDiff +
                                                      CollageSlotTransform
                                                          .pinchScaleDeadZone,
                                                );
                                          effectiveGestureScale =
                                              1.0 + adjustedDiff;
                                        }
                                      }
                                      final double nextScale =
                                          (_startScale * effectiveGestureScale)
                                              .clamp(
                                                CollageSlotTransform.minScale,
                                                CollageSlotTransform.maxScale,
                                              );
                                      final Offset nextMaxPx =
                                          CollageSlotTransform.maxPanPixelsForSlot(
                                            scale: nextScale,
                                            slotSize: slotSize,
                                          );
                                      Offset nextOffset = Offset.zero;
                                      bool nextSnappedX = false;
                                      bool nextSnappedY = false;

                                      if (nextMaxPx != Offset.zero) {
                                        final double maxNormX =
                                            nextMaxPx.dx / scaleFactor;
                                        final double maxNormY =
                                            nextMaxPx.dy / scaleFactor;
                                        final Offset rawDelta =
                                            details.localFocalPoint -
                                            _startFocal;
                                        if (details.pointerCount >= 2) {
                                          _panUnlocked = true;
                                          _panAnchorFocal = _startFocal;
                                        } else if (!_panUnlocked) {
                                          if (rawDelta.distance >=
                                              CollageSlotTransform
                                                  .singleFingerPanDeadZone) {
                                            _panUnlocked = true;
                                            _panAnchorFocal =
                                                details.localFocalPoint;
                                          }
                                        }
                                        final Offset effectiveDeltaNormalized =
                                            _panUnlocked
                                            ? (details.localFocalPoint -
                                                      _panAnchorFocal) /
                                                  scaleFactor
                                            : Offset.zero;
                                        final Offset rawOffset =
                                            _startOffset +
                                            effectiveDeltaNormalized;
                                        final snapped =
                                            widget.magneticGuidesEnabled
                                            ? CollageSlotTransform.applyMagneticSnap(
                                                rawOffset,
                                                maxOffsetX: maxNormX,
                                                maxOffsetY: maxNormY,
                                              )
                                            : (
                                                offset: Offset(
                                                  rawOffset.dx.clamp(
                                                    -maxNormX,
                                                    maxNormX,
                                                  ),
                                                  rawOffset.dy.clamp(
                                                    -maxNormY,
                                                    maxNormY,
                                                  ),
                                                ),
                                                snappedX: false,
                                                snappedY: false,
                                              );
                                        nextOffset = snapped.offset;
                                        nextSnappedX = snapped.snappedX;
                                        nextSnappedY = snapped.snappedY;
                                      }

                                      if ((nextSnappedX && !_snappedX) ||
                                          (nextSnappedY && !_snappedY)) {
                                        V3HapticsBridge.trigger('light_tap');
                                      }
                                      if (!_isInteracting ||
                                          _snappedX != nextSnappedX ||
                                          _snappedY != nextSnappedY) {
                                        setState(() {
                                          _isInteracting = true;
                                          _snappedX = nextSnappedX;
                                          _snappedY = nextSnappedY;
                                        });
                                      }
                                      widget.onInteractionSnapChanged?.call(
                                        true,
                                        nextSnappedX,
                                        nextSnappedY,
                                      );
                                      widget.onTransformChanged(
                                        CollageSlotTransform(
                                          scale: nextScale,
                                          offset: nextOffset,
                                        ),
                                      );
                                    }
                                    ..onEnd = (_) {
                                      final CollageSlotTransform cur =
                                          widget.transformListenable.value;
                                      final CollageSlotTransform settled =
                                          CollageSlotTransform.resolveSettledTransform(
                                            current: cur,
                                            slotSize: slotSize,
                                            scaleFactor: scaleFactor,
                                            snapCenter:
                                                widget.magneticGuidesEnabled,
                                          );
                                      _gestureUsedMultiTouch = false;
                                      _scaleUnlocked = false;
                                      _panUnlocked = false;
                                      if (_isInteracting ||
                                          _snappedX ||
                                          _snappedY) {
                                        setState(() {
                                          _isInteracting = false;
                                          _snappedX = false;
                                          _snappedY = false;
                                        });
                                      }
                                      widget.onInteractionSnapChanged?.call(
                                        false,
                                        false,
                                        false,
                                      );
                                      _triggerLightRebound(
                                        from: cur,
                                        to: settled,
                                      );
                                    };
                                },
                              ),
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
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// 拼图分格专属缩放手势识别器：
/// - 未放大态（[allowSingleFingerPan] 为 `false`）单指移动超 `kTouchSlop`（18dp）时退出手势竞技场，
///   礼让外层 `SingleChildScrollView` 滚动，同时留足真机两指触屏时间差容错；
/// - 双指落下（`pointerCount >= 2`）立即 `accept` 锁定竞技场接管等比缩放与微调。
class _CollageSlotScaleGestureRecognizer extends ScaleGestureRecognizer {
  _CollageSlotScaleGestureRecognizer({super.debugOwner});

  bool allowSingleFingerPan = false;
  final Map<int, Offset> _pointerDownPositions = <int, Offset>{};
  bool _rejectedSingleFinger = false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _pointerDownPositions[event.pointer] = event.position;
    super.addAllowedPointer(event);
    if (_pointerDownPositions.length >= 2) {
      _rejectedSingleFinger = false;
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent &&
        !allowSingleFingerPan &&
        !_rejectedSingleFinger &&
        _pointerDownPositions.length == 1) {
      final Offset? origin = _pointerDownPositions[event.pointer];
      if (origin != null && (event.position - origin).distance > kTouchSlop) {
        _rejectedSingleFinger = true;
        resolve(GestureDisposition.rejected);
        stopTrackingPointer(event.pointer);
        _pointerDownPositions.remove(event.pointer);
        return;
      }
    }
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _pointerDownPositions.remove(event.pointer);
      if (_pointerDownPositions.isEmpty) {
        _rejectedSingleFinger = false;
      }
    }
    super.handleEvent(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _pointerDownPositions.clear();
    _rejectedSingleFinger = false;
    super.didStopTrackingLastPointer(pointer);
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
