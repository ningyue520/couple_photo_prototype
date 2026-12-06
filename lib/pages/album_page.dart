import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/haptics_service.dart';
import '../services/media_import_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/photo_warmup_service.dart';
import '../services/vault_service.dart';
import '../services/vault_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/album_day_chapters.dart';
import '../utils/image_providers.dart';
import '../widgets/album_action_sheets.dart';
import '../widgets/album_chapter_toc_sheet.dart';
import '../widgets/album_cover_crop_sheet.dart';
import '../widgets/create_album_sheet.dart';
import '../widgets/detent_pinch_zoom_stage.dart';
import '../widgets/floating_import_progress_pill.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/gallery_photo_card.dart';
import '../widgets/glass_toast.dart';
import '../widgets/grid_drag_select_controller.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/photo_zoom_route.dart';
import '../widgets/silk_shader_canvas.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';
import '../widgets/wax_envelope_export_sheet.dart';
import 'album/desk_album_layout.dart';
import 'editorial_collage_studio_page.dart';
import 'local_media_picker_page.dart';
import 'memory_player_page.dart';
import 'photo_compare_page.dart';
import 'photo_viewer_page.dart';
import 'quick_triage_page.dart';
import 'vault_gate_page.dart';

enum AlbumLayoutMode { editorial, grid }

enum _AlbumPhotoFilter { all, featured, motion }

/// 页面一：沉浸式相册内页（V4）：
/// - 45% 屏高杂志级无框封面 + 自适应主题联动 JewelPlayButton
/// - 封面下方克制吸顶「画册 | 网格」切换栏（绝不遮挡画面）
/// - 重做画册流：横图 100% 宽、竖图 84% 交替错落，短句/时间/地点排在图正下方绝不孤字折行
/// - PhotoZoomRoute 单图层零重影转场 + 支持选图加图、设封面、改短句、移动与删除
class AlbumPage extends StatefulWidget {
  const AlbumPage({
    super.key,
    required this.albumId,
    required this.libraryStore,
    required this.interactionStore,
  });

  final String albumId;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;

  @override
  State<AlbumPage> createState() => _AlbumPageState();
}

class _AlbumPageState extends State<AlbumPage> {
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<String?> _hiddenSourcePhotoId = ValueNotifier<String?>(null);
  final Map<String, GlobalKey> _itemKeys = <String, GlobalKey>{};
  final Map<String, GlobalKey> _chapterKeys = <String, GlobalKey>{};
  final ValueNotifier<int> _activeChapterIndex = ValueNotifier<int>(0);
  late final Listenable _storeListenable;
  List<AlbumDayChapter> _lastChapters = const <AlbumDayChapter>[];
  Timer? _chapterDetectThrottleTimer;
  bool _pendingChapterDetect = false;

  // 记忆化派生列表缓存：避免每次多选、吸顶切换或无关互动刷新全量重扫分章/精选/动态。
  int _cachedLibRev = -1;
  int _cachedIntRev = -1;
  AlbumModel? _cachedAlbumRef;
  _AlbumPhotoFilter? _cachedFilterForChapters;
  List<PhotoItem> _cachedMotionPhotos = const <PhotoItem>[];
  List<PhotoItem> _cachedFeaturedPhotos = const <PhotoItem>[];
  List<AlbumDayChapter> _cachedDayChapters = const <AlbumDayChapter>[];
  List<PhotoItem> _cachedDisplayPhotos = const <PhotoItem>[];
  GalleryThemeId? _cachedMaterialThemeId;
  ThemeData? _cachedMaterialThemeData;

  static const double _stickyTwoRowBarHeight = 92.0;
  static const double _stickyOneRowBarHeight = 54.0;
  bool _lastHasPhotosForSticky = true;

  ThemeData _materialThemeFor(AdaptivePhotoTheme theme) {
    final pack = theme.pack;
    if (_cachedMaterialThemeData != null && _cachedMaterialThemeId == pack.id) {
      return _cachedMaterialThemeData!;
    }
    _cachedMaterialThemeId = pack.id;
    _cachedMaterialThemeData = AppTheme.buildTheme(
      isLight: !pack.isDark,
      pack: pack,
    );
    return _cachedMaterialThemeData!;
  }

  static const List<PinchZoomDetent<int>> _gridPinchDetents =
      <PinchZoomDetent<int>>[
        PinchZoomDetent<int>(value: 2, label: '2列', visualColumns: 2.0),
        PinchZoomDetent<int>(value: 3, label: '3列', visualColumns: 3.0),
        PinchZoomDetent<int>(value: 4, label: '4列', visualColumns: 4.0),
      ];

  AlbumLayoutMode _layoutMode = AlbumLayoutMode.editorial;
  _AlbumPhotoFilter _photoFilter = _AlbumPhotoFilter.all;
  int _gridColumns = 3;
  final ValueNotifier<double> _scrollRatio = ValueNotifier<double>(0.0);
  final GridDragSelectController _dragSelectController =
      GridDragSelectController();
  double _lastHeroHeight = 320.0;
  bool _isHeaderPinned = false;
  bool _isSelecting = false;
  bool _isReordering = false;
  bool _isTrashBusy = false;
  bool _isVaultBusy = false;
  bool _importFlowBusy = false;
  bool _pickingAudio = false;
  final Set<String> _selectedPhotoIds = <String>{};

  @override
  void initState() {
    super.initState();
    _storeListenable = Listenable.merge(<Listenable>[
      widget.libraryStore,
      widget.interactionStore,
    ]);
    _scrollController.addListener(_onScroll);
    widget.libraryStore.prioritizeAlbumPalette(widget.albumId);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final album = widget.libraryStore.albumById(widget.albumId);
      if (album != null && album.photos.isNotEmpty) {
        unawaited(PhotoWarmupService.warmupEditorialBatch(context, album));
      }
    });
  }

  @override
  void dispose() {
    _chapterDetectThrottleTimer?.cancel();
    _chapterDetectThrottleTimer = null;
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    _scrollRatio.dispose();
    _dragSelectController.dispose();
    _hiddenSourcePhotoId.dispose();
    _activeChapterIndex.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final maxScroll = math.max(1.0, pos.maxScrollExtent);
    final ratio = (pos.pixels / maxScroll).clamp(0.0, 1.0);
    final pinned = pos.pixels >= (_lastHeroHeight - 12.0);
    if ((ratio - _scrollRatio.value).abs() > 0.015) {
      _scrollRatio.value = ratio;
    }
    if (pinned != _isHeaderPinned && mounted) {
      setState(() {
        _isHeaderPinned = pinned;
      });
    }
    _scheduleThrottledChapterDetect();
  }

  GlobalKey _keyForChapter(String dateKey) {
    return _chapterKeys.putIfAbsent(dateKey, GlobalKey.new);
  }

  double _currentStickyBarTotalHeight(BuildContext context) {
    final topPad = MediaQuery.paddingOf(context).top;
    return topPad +
        (_lastHasPhotosForSticky
            ? _stickyTwoRowBarHeight
            : _stickyOneRowBarHeight);
  }

  void _scheduleThrottledChapterDetect() {
    if (!mounted || _lastChapters.length < 2) return;
    if (_chapterDetectThrottleTimer != null) {
      _pendingChapterDetect = true;
      return;
    }
    _updateActiveChapterFromScroll();
    _chapterDetectThrottleTimer = Timer(const Duration(milliseconds: 60), () {
      _chapterDetectThrottleTimer = null;
      if (!mounted) return;
      if (_pendingChapterDetect) {
        _pendingChapterDetect = false;
        _updateActiveChapterFromScroll();
      }
    });
  }

  void _updateActiveChapterFromScroll() {
    if (!mounted || _lastChapters.length < 2) return;
    final double thresholdY = _currentStickyBarTotalHeight(context) + 16.0;
    int? detectedIndex;
    for (var i = 0; i < _lastChapters.length; i++) {
      final ctx = _chapterKeys[_lastChapters[i].dateKey]?.currentContext;
      if (ctx == null || !ctx.mounted) continue;
      final renderObj = ctx.findRenderObject();
      if (renderObj is! RenderBox || !renderObj.hasSize) continue;
      final top = renderObj.localToGlobal(Offset.zero).dy;
      if (top <= thresholdY) {
        detectedIndex = i;
      } else if (detectedIndex == null) {
        detectedIndex = i;
        break;
      }
    }
    if (detectedIndex != null && detectedIndex != _activeChapterIndex.value) {
      _activeChapterIndex.value = detectedIndex;
    }
  }

  Future<void> _openCoverCropSheet(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    final cover = album.coverPhotoOrNull;
    if (cover == null) {
      GlassToast.show(
        context,
        '请先往这本相册里添加照片后再调整封面构图',
        theme: theme,
        icon: Icons.photo_library_outlined,
      );
      return;
    }
    final result = await showAlbumCoverCropSheet(
      context,
      theme: theme,
      album: album,
    );
    if (!mounted || result == null) return;
    widget.libraryStore.updateAlbumCoverCrop(
      album.albumId,
      coverAssetPath: cover.assetPath,
      alignmentX: result.alignmentX,
      alignmentY: result.alignmentY,
      scale: result.scale,
    );
    GlassToast.show(
      context,
      '已保存封面构图',
      theme: theme,
      icon: Icons.crop_rounded,
    );
  }

  Future<void> _openChapterTocSheet(
    AlbumModel album,
    List<AlbumDayChapter> chapters,
    List<PhotoItem> orderedPhotos,
    AdaptivePhotoTheme theme,
  ) async {
    if (chapters.length < 2) return;
    final selected = await showAlbumChapterTocSheet(
      context,
      theme: theme,
      album: album,
      chapters: chapters,
      activeChapterIndex: _activeChapterIndex.value,
    );
    if (!mounted || selected == null) return;
    _jumpToChapter(selected, chapters, orderedPhotos);
  }

  bool _scrollToChapterExact(
    String dateKey, {
    required Duration duration,
  }) {
    if (!mounted || !_scrollController.hasClients) return false;
    final ctx = _chapterKeys[dateKey]?.currentContext;
    if (ctx == null || !ctx.mounted) return false;
    final renderObj = ctx.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize) return false;

    final double targetTopY = _currentStickyBarTotalHeight(context) + 8.0;
    final double currentTopY = renderObj.localToGlobal(Offset.zero).dy;
    final double delta = currentTopY - targetTopY;
    final double maxExtent = _scrollController.position.maxScrollExtent;
    final double targetOffset =
        (_scrollController.offset + delta).clamp(0.0, maxExtent);

    if ((targetOffset - _scrollController.offset).abs() < 1.0) {
      return true;
    }
    if (duration <= Duration.zero) {
      _scrollController.jumpTo(targetOffset);
    } else {
      unawaited(
        _scrollController.animateTo(
          targetOffset,
          duration: duration,
          curve: Curves.easeOutCubic,
        ),
      );
    }
    return true;
  }

  void _refineChapterJumpPostFrame(
    String dateKey, {
    required Duration duration,
    int remainingAttempts = 2,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final aligned = _scrollToChapterExact(dateKey, duration: duration);
      if (!aligned && remainingAttempts > 1) {
        _refineChapterJumpPostFrame(
          dateKey,
          duration: duration,
          remainingAttempts: remainingAttempts - 1,
        );
      }
    });
  }

  void _jumpToChapter(
    AlbumDayChapter target,
    List<AlbumDayChapter> chapters,
    List<PhotoItem> orderedPhotos,
  ) {
    final targetIdx = chapters.indexWhere((c) => c.dateKey == target.dateKey);
    if (targetIdx < 0) return;
    _activeChapterIndex.value = targetIdx;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final duration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 280);

    // 已挂载在视口树内时直接按真实吸顶高度精准滚动，绝不被 120–140dp 吸顶轻栏遮挡。
    if (_scrollToChapterExact(target.dateKey, duration: duration)) {
      return;
    }

    if (!_scrollController.hasClients) return;
    int photosBefore = 0;
    for (var i = 0; i < targetIdx; i++) {
      photosBefore += chapters[i].photos.length;
    }
    final maxExtent = _scrollController.position.maxScrollExtent;
    final double ratio = orderedPhotos.isEmpty
        ? 0.0
        : (photosBefore / orderedPhotos.length).clamp(0.0, 1.0);
    final double bodyScrollable = math.max(0.0, maxExtent - _lastHeroHeight);
    final double approxOffset = (targetIdx == 0
            ? _lastHeroHeight
            : (_lastHeroHeight + ratio * bodyScrollable))
        .clamp(0.0, maxExtent);

    if (reduceMotion) {
      _scrollController.jumpTo(approxOffset);
      // reduceMotion 下同样补跑 post-frame 二次精校，修正横竖图混排导致的估算偏差。
      _refineChapterJumpPostFrame(target.dateKey, duration: Duration.zero);
    } else {
      unawaited(
        _scrollController
            .animateTo(
              approxOffset,
              duration: duration,
              curve: Curves.easeOutCubic,
            )
            .whenComplete(() {
              if (!mounted) return;
              _refineChapterJumpPostFrame(
                target.dateKey,
                duration: const Duration(milliseconds: 160),
              );
            }),
      );
    }
  }

  Future<void> _editDayChapterTitle(
    AlbumModel album,
    AlbumDayChapter chapter,
    AdaptivePhotoTheme theme,
  ) async {
    HapticsService.instance.trigger(HapticCue.lightTap);
    final controller = TextEditingController(text: chapter.customTitle ?? '');
    String? nextValue;
    try {
      nextValue = await showGalleryModalSheet<String>(
        context: context,
        theme: theme,
        sheetKey: const Key('album_chapter_title_sheet'),
        title: '${chapter.displayTag}${chapter.shortDateLabel.isNotEmpty ? ' · ${chapter.shortDateLabel}' : ''}',
        subtitle: '编辑当日小标题',
        builder: (sheetCtx) {
          return MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.15,
            child: KeyboardAwareSheetWrapper(
              theme: theme,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  TextField(
                    key: const Key('album_chapter_title_input'),
                    controller: controller,
                    maxLength: 24,
                    autofocus: true,
                    textInputAction: TextInputAction.done,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 14.5,
                    ),
                    decoration: InputDecoration(
                      hintText: chapter.defaultLocation.isNotEmpty
                          ? '默认：${chapter.defaultLocation}（留空可恢复默认）'
                          : '写一句当日小标题（最多 24 字）',
                      hintStyle: ThemeTypography.metaStyle(
                        color: theme.textSecondary.withValues(alpha: 0.7),
                        fontSize: 13.0,
                      ),
                      filled: true,
                      fillColor: theme.surfaceSecondary.withValues(
                        alpha: theme.isLight ? 0.65 : 0.55,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: theme.cardBorderColor,
                          width: 0.6,
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: theme.cardBorderColor,
                          width: 0.6,
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: theme.accent,
                          width: 1.0,
                        ),
                      ),
                    ),
                    onSubmitted: (val) {
                      if (ModalRoute.of(sheetCtx)?.isCurrent != true) {
                        return;
                      }
                      Navigator.of(sheetCtx).pop(val);
                    },
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      TextButton(
                        onPressed: () {
                          if (ModalRoute.of(sheetCtx)?.isCurrent != true) {
                            return;
                          }
                          Navigator.of(sheetCtx).pop('');
                        },
                        child: Text(
                          '恢复默认',
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 13,
                          ),
                        ),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: () {
                          if (ModalRoute.of(sheetCtx)?.isCurrent != true) {
                            return;
                          }
                          Navigator.of(sheetCtx).pop(null);
                        },
                        child: Text(
                          '取消',
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 13,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      SpringPressable(
                        key: const Key('album_chapter_title_save_btn'),
                        onTap: () {
                          if (ModalRoute.of(sheetCtx)?.isCurrent != true) {
                            return;
                          }
                          Navigator.of(sheetCtx).pop(controller.text);
                        },
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.controlActiveBg,
                          ),
                          child: Text(
                            '保存',
                            style: ThemeTypography.metaStyle(
                              color: theme.controlActiveFg,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      );
    } finally {
      controller.dispose();
    }

    if (!mounted || nextValue == null) return;
    final trimmed = nextValue.trim();
    widget.libraryStore.setAlbumDayChapterTitle(
      album.albumId,
      chapter.dateKey,
      trimmed,
    );
    HapticsService.instance.trigger(HapticCue.lightTap);
    GlassToast.show(
      context,
      trimmed.isEmpty ? '已恢复默认章节名' : '已更新 ${chapter.displayTag} 标题',
      theme: theme,
      icon: Icons.check_circle_outline_rounded,
    );
  }

  void _syncHeaderPinnedFromPosition() {
    if (!mounted) return;
    final bool pinned = _scrollController.hasClients &&
        _scrollController.position.pixels >= (_lastHeroHeight - 12.0);
    if (pinned != _isHeaderPinned) {
      setState(() {
        _isHeaderPinned = pinned;
      });
    }
  }

  void _scheduleSyncHeaderPinned() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncHeaderPinnedFromPosition();
    });
  }

  GlobalKey _keyForPhoto(String photoId) {
    return _itemKeys.putIfAbsent(photoId, GlobalKey.new);
  }

  Rect? _resolveSourceRect(String photoId) {
    final key = _itemKeys[photoId];
    final ctx = key?.currentContext;
    if (ctx == null) return null;
    final renderObj = ctx.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize) return null;
    final topLeft = renderObj.localToGlobal(Offset.zero);
    return topLeft & renderObj.size;
  }

  Future<void> _addPhotosToThisAlbum(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_importFlowBusy) return;
    _importFlowBusy = true;
    try {
      final result = await showLocalMediaPickerPage(
        context,
        theme: theme,
        libraryStore: widget.libraryStore,
        initialAlbumId: album.albumId,
        lockTargetAlbum: true,
        enableBackgroundImport: true,
      );
      if (result == null || result.queuedInBackground || result.records.isEmpty || !mounted) {
        return;
      }
      final store = widget.libraryStore;
      if (store.albumById(result.targetAlbumId) == null) {
        GlassToast.show(
          context,
          '该相册已移除，未能写入照片',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      try {
        await store.addPhotosToAlbum(result.targetAlbumId, result.records);
        if (mounted &&
            await saveImportedPhotos(
              context,
              store,
              result.records,
              theme: theme,
            )) {
          V3HapticsBridge.trigger('heart_bloom');
        }
      } catch (error) {
        if (!mounted) return;
        GlassToast.show(
          context,
          _describeTrashFailure(error, fallback: '收录照片失败，请稍后重试'),
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      _importFlowBusy = false;
    }
  }

  Future<void> _openViewer(
    AlbumModel album,
    List<PhotoItem> photos,
    int index,
  ) async {
    if (photos.isEmpty || index < 0 || index >= photos.length) {
      return;
    }
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final tier = _layoutMode == AlbumLayoutMode.editorial
        ? PhotoDecodeTier.editorialCard
        : PhotoDecodeTier.microGrid;

    final thumbProviders = <String, ImageProvider>{};
    final entries = <LibraryPhotoEntry>[];
    for (final p in photos) {
      entries.add(LibraryPhotoEntry(album: album, photo: p));
      thumbProviders[p.id] = PhotoImageProviders.stillForTier(
        p.assetPath,
        tier: tier,
        logicalScreenWidth: _layoutMode == AlbumLayoutMode.editorial
            ? screenWidth * 0.92
            : screenWidth / 3,
        devicePixelRatio: dpr,
        isAnimated: p.isAnimatedImage,
        sha256: p.sha256,
      );
    }

    final initial = photos[index];
    final handle = PhotoZoomHandle(
      initialPhoto: initial,
      initialProvider: thumbProviders[initial.id]!,
      sourceRadius: 12.0,
    );

    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      PhotoZoomRoute(
        handle: handle,
        resolveSourceRect: _resolveSourceRect,
        hiddenPhotoIdNotifier: _hiddenSourcePhotoId,
        pageBuilder: (routeCtx, routeAnimation, hideViewerPhotoNotifier) {
          return PhotoViewerPage(
            entries: entries,
            initialIndex: index,
            interactionStore: widget.interactionStore,
            libraryStore: widget.libraryStore,
            thumbnailProviders: thumbProviders,
            zoomHandle: handle,
            hideViewerPhotoNotifier: hideViewerPhotoNotifier,
            hiddenSourcePhotoIdNotifier: _hiddenSourcePhotoId,
            onRequestEditPhoto: (ctx, entry) {
              return showEditPhotoMetaDialog(
                ctx,
                libraryStore: widget.libraryStore,
                entry: entry,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: widget.libraryStore.effectiveGalleryTheme(),
                  photo: entry.photo,
                  ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
                ),
              );
            },
            onRequestMovePhoto: (ctx, entry) async {
              final targetId = await showMovePhotosSheet(
                ctx,
                libraryStore: widget.libraryStore,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: widget.libraryStore.effectiveGalleryTheme(),
                  photo: entry.photo,
                  ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
                ),
                excludeAlbumId: entry.album.albumId,
              );
              if (targetId != null) {
                widget.libraryStore.movePhotos(
                  fromAlbumId: entry.album.albumId,
                  toAlbumId: targetId,
                  photoIds: <String>[entry.photo.id],
                );
              }
            },
          );
        },
      ),
    );
  }

  Future<void> _playMemory(AlbumModel album) async {
    if (album.photos.isEmpty) {
      GlassToast.show(
        context,
        '请先往这本相册里添加照片哦',
        theme: AdaptivePhotoTheme.fromAlbumWithPack(
          album,
          themeId: widget.libraryStore.effectiveGalleryTheme(),
          ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
        ),
        icon: Icons.photo_library_outlined,
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => MemoryPlayerPage(
          album: album,
          store: widget.interactionStore,
          libraryStore: widget.libraryStore,
        ),
      ),
    );
  }

  Future<void> _showAlbumMoreMenu(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    V3HapticsBridge.trigger('light_tap');
    final action = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      title: album.title,
      contentPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      maxHeightFactor: 0.85,
      builder: (sheetCtx) {
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ListTile(
                leading: Icon(Icons.edit_outlined, color: theme.accent),
                title: Text(
                  '编辑相册名称 / 分类 / 封面',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('edit'),
              ),
              if (album.coverPhotoOrNull != null) ...<Widget>[
                Divider(height: 1, color: theme.dividerColor),
                ListTile(
                  key: const Key('album_cover_crop_action'),
                  leading: Icon(Icons.crop_rounded, color: theme.accent),
                  title: Text(
                    '调整封面构图',
                    style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                  ),
                  subtitle: Text(
                    album.hasCustomCoverCrop
                        ? '已自定义构图 · 轻点拖动微调'
                        : '拖动与缩放，无损对齐主画报与分册封面',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                  onTap: () => Navigator.of(sheetCtx).pop('cover_crop'),
                ),
              ],
              if (album.photos.length >= 2) ...<Widget>[
                Divider(height: 1, color: theme.dividerColor),
                ListTile(
                  key: const Key('album_more_reorder_tile'),
                  leading: Icon(
                    Icons.drag_indicator_rounded,
                    color: theme.accent,
                  ),
                  title: Text(
                    _isReordering ? '退出拖拽排序' : '长按拖拽自定义排序',
                    style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                  ),
                  subtitle: Text(
                    album.customOrderEnabled
                        ? '当前：自定义顺序 · 可一键恢复按时间排序'
                        : '当前：按时间排序 · 长按照片浮起互换位置',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                  onTap: () => Navigator.of(sheetCtx).pop('toggle_reorder'),
                ),
              ],
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_more_bgm_tile'),
                leading: Icon(Icons.music_note_rounded, color: theme.accent),
                title: Text(
                  '剧场配乐',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                subtitle: Text(
                  album.hasCustomBgm
                      ? (album.bgmTitle?.trim().isNotEmpty == true
                            ? album.bgmTitle!.trim()
                            : '专属配乐')
                      : '默认 · 海浪轻语',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('bgm'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_more_play_tile'),
                leading: Icon(
                  Icons.play_circle_outline_rounded,
                  color: theme.accent,
                ),
                title: Text(
                  '放映这本相册',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('play'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_more_wax_envelope_tile'),
                leading: Icon(
                  Icons.mark_email_unread_outlined,
                  color: theme.accent,
                ),
                title: Text(
                  '封缄寄给 TA（火漆信封）',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                subtitle: Text(
                  '打包本册照片、悄悄话与配乐离线分享',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('wax_envelope'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_quick_triage_tile'),
                leading: Icon(Icons.bolt_rounded, color: theme.accent),
                title: Text(
                  '闪电筛图',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                subtitle: Text(
                  '左滑待删 · 右滑保留 · 上滑心动',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('triage'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(Icons.checklist_rounded, color: theme.accent),
                title: Text(
                  '批量管理相册内照片',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('select'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: theme.dangerColor,
                ),
                title: Text(
                  '删除整本相册',
                  style: ThemeTypography.bodyStyle(color: theme.dangerColor),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('delete'),
              ),
            ],
          ),
        );
      },
    );

    if (!mounted) return;
    if (action == 'toggle_reorder') {
      _toggleReorderMode(album, theme);
      return;
    }
    if (action == 'edit') {
      await showCreateOrEditAlbumSheet(
        context,
        libraryStore: widget.libraryStore,
        theme: theme,
        existingAlbum: album,
      );
    } else if (action == 'cover_crop') {
      await _openCoverCropSheet(album, theme);
    } else if (action == 'bgm') {
      await _showAlbumBgmSheet(album, theme);
    } else if (action == 'play') {
      await _playMemory(album);
    } else if (action == 'wax_envelope') {
      final latestAlbum = widget.libraryStore.albumById(album.albumId) ?? album;
      if (latestAlbum.photos.isEmpty) {
        GlassToast.show(
          context,
          '请先往这本相册里添加照片后再封缄寄出哦',
          theme: theme,
          icon: Icons.photo_library_outlined,
        );
        return;
      }
      await showWaxEnvelopeExportSheet(
        context,
        theme: theme,
        album: latestAlbum,
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
      );
    } else if (action == 'triage') {
      await _openQuickTriage(album, theme);
    } else if (action == 'select') {
      setState(() {
        _isSelecting = true;
        _selectedPhotoIds.clear();
      });
    } else if (action == 'delete') {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (dCtx) => AlertDialog(
          backgroundColor: theme.paperFrameBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          title: Text('删除「${album.title}」？',
              style: TextStyle(color: theme.textPrimary, fontSize: 17)),
          content: Text(
            '相册内 ${album.photos.length} 帧记录将移入 30 天回收站，30 天内随时可恢复。',
            style: TextStyle(color: theme.textSecondary, fontSize: 13.5),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                Navigator.of(dCtx).pop(false);
              },
              child: Text('取消', style: TextStyle(color: theme.textSecondary)),
            ),
            TextButton(
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                Navigator.of(dCtx).pop(true);
              },
              child: Text('删除',
                  style: TextStyle(color: theme.dangerColor)),
            ),
          ],
        ),
      );
      if (confirm == true && mounted) {
        if (_isTrashBusy) return;
        _isTrashBusy = true;
        final messenger = ScaffoldMessenger.maybeOf(context);
        final safeBottom = MediaQuery.paddingOf(context).bottom;
        try {
          final batchId = await widget.libraryStore.softDeleteAlbum(
            album.albumId,
          );
          if (!mounted) return;
          if (batchId == null) {
            GlassToast.show(
              context,
              '该相册已变化，请稍后重试',
              theme: theme,
              icon: Icons.info_outline_rounded,
            );
            return;
          }
          V3HapticsBridge.trigger('glass_switch');
          _showTrashUndoBar(
            messenger: messenger,
            theme: theme,
            message: '已将「${album.title}」移入 30 天回收站',
            batchId: batchId,
            bottomMargin: safeBottom + 78,
          );
          if (Navigator.of(context).canPop()) {
            Navigator.of(context).pop();
          }
        } catch (error) {
          if (!mounted) return;
          GlassToast.show(
            context,
            _describeTrashFailure(
              error,
              fallback: '删除相册失败，原相册已保留，请重试',
            ),
            theme: theme,
            icon: Icons.error_outline_rounded,
          );
        } finally {
          _isTrashBusy = false;
        }
      }
    }
  }

  Future<void> _openQuickTriage(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (album.photos.isEmpty) {
      GlassToast.show(
        context,
        '请先往这本相册里添加照片哦',
        theme: theme,
        icon: Icons.photo_library_outlined,
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    final result = await Navigator.of(context).push<QuickTriageResult?>(
      GalleryPageRoute<QuickTriageResult?>(
        builder: (_) => QuickTriagePage(
          albumId: album.albumId,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
        ),
      ),
    );
    if (!mounted || result == null || !result.hasDeletedBatch) return;
    final latestAlbum = widget.libraryStore.albumById(album.albumId);
    final remainingMotion = latestAlbum == null
        ? 0
        : widget.libraryStore
              .photosInAlbumFiltered(album.albumId, onlyMotion: true)
              .length;
    if (_photoFilter == _AlbumPhotoFilter.motion && remainingMotion == 0) {
      setState(() {
        _photoFilter = _AlbumPhotoFilter.all;
      });
    }
    _showTrashUndoBar(
      messenger: ScaffoldMessenger.maybeOf(context),
      theme: theme,
      message: '已将 ${result.deletedCount} 张照片移入 30 天回收站',
      batchId: result.deletedBatchId!,
      bottomMargin: MediaQuery.paddingOf(context).bottom + 78,
    );
  }

  Future<void> _openCompareSelected(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedPhotoIds.length != 2) return;
    final selected = album.photos
        .where((p) => _selectedPhotoIds.contains(p.id))
        .toList(growable: false);
    if (selected.length != 2) return;
    V3HapticsBridge.trigger('light_tap');
    String? eliminatedBatchId;
    String? eliminatedPhotoId;
    await Navigator.of(context).push<PhotoItem?>(
      GalleryPageRoute<PhotoItem?>(
        builder: (_) => PhotoComparePage(
          photoA: selected[0],
          photoB: selected[1],
          albumId: album.albumId,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          onEliminate: (target) async {
            final batchId = await widget.libraryStore.softDeletePhotos(
              albumId: album.albumId,
              photoIds: <String>[target.id],
            );
            if (batchId == null) {
              throw const AlbumDeletionException(
                committed: false,
                cause: 'photo_not_found',
              );
            }
            eliminatedBatchId = batchId;
            eliminatedPhotoId = target.id;
          },
        ),
      ),
    );
    if (!mounted) return;
    if (eliminatedBatchId == null || eliminatedPhotoId == null) return;
    final latestAlbum = widget.libraryStore.albumById(album.albumId);
    final validIds =
        latestAlbum?.photos.map((p) => p.id).toSet() ?? const <String>{};
    final remainingMotion = latestAlbum == null
        ? 0
        : widget.libraryStore
              .photosInAlbumFiltered(album.albumId, onlyMotion: true)
              .length;
    setState(() {
      _selectedPhotoIds.remove(eliminatedPhotoId);
      _selectedPhotoIds.removeWhere((id) => !validIds.contains(id));
      if (_selectedPhotoIds.isEmpty) {
        _isSelecting = false;
      }
      if (_photoFilter == _AlbumPhotoFilter.motion && remainingMotion == 0) {
        _photoFilter = _AlbumPhotoFilter.all;
      }
    });
    V3HapticsBridge.trigger('glass_switch');
    _showTrashUndoBar(
      messenger: ScaffoldMessenger.maybeOf(context),
      theme: theme,
      message: '已将淘汰照片移入 30 天回收站',
      batchId: eliminatedBatchId!,
      bottomMargin: MediaQuery.paddingOf(context).bottom + 78,
    );
  }

  Future<void> _moveSelectedPhotosToVault(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedPhotoIds.isEmpty || _isVaultBusy) return;
    final vaultStore = VaultScope.readMaybeOf(context);
    if (vaultStore == null) {
      GlassToast.show(
        context,
        '当前环境暂未启用隐私暗室',
        theme: theme,
        icon: Icons.lock_outline_rounded,
      );
      return;
    }
    _isVaultBusy = true;
    try {
      if (!vaultStore.isUnlocked) {
        V3HapticsBridge.trigger('light_tap');
        await Navigator.of(context).push<bool>(
          GalleryPageRoute<bool>(
            builder: (_) => VaultGatePage(
              libraryStore: widget.libraryStore,
              interactionStore: widget.interactionStore,
              vaultStore: vaultStore,
              popOnUnlock: true,
            ),
          ),
        );
        if (!mounted || !vaultStore.isUnlocked) return;
      }
      final ids = _selectedPhotoIds.toList(growable: false);
      if (ids.isEmpty) return;
      final result = await vaultStore.movePhotosToVaultDetailed(
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
        sourceAlbumId: album.albumId,
        photoIds: ids,
      );
      if (!mounted) return;
      if (result.isFailed) {
        final errorText =
            (result.errorCode != null && result.errorCode!.trim().isNotEmpty)
            ? DiagnosticLogService.describeStructuredError(result.errorCode)
            : (result.message.trim().isNotEmpty
                  ? result.message.trim()
                  : '移入隐私暗室失败，请稍后重试');
        GlassToast.show(
          context,
          errorText,
          theme: theme,
          icon: Icons.lock_outline_rounded,
        );
        return;
      }
      if (result.isCompleted && result.count == 0) {
        GlassToast.show(
          context,
          '仅支持将本机导入的照片移入隐私暗室',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      if (result.isInProgress) {
        V3HapticsBridge.trigger('light_tap');
        GlassToast.show(
          context,
          '迁移尚在处理，将在重试或解锁后自动完成',
          theme: theme,
          icon: Icons.hourglass_top_rounded,
          duration: const Duration(milliseconds: 2400),
        );
      } else {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          '已移入隐私暗室（${result.count} 张）',
          theme: theme,
          icon: Icons.lock_rounded,
        );
      }
      if (widget.libraryStore.albumById(album.albumId) == null) {
        if (Navigator.of(context).canPop()) {
          Navigator.of(context).pop();
        }
        return;
      }
      final remainingMotion = widget.libraryStore
          .photosInAlbumFiltered(album.albumId, onlyMotion: true)
          .length;
      setState(() {
        _selectedPhotoIds.clear();
        _isSelecting = false;
        if (_photoFilter == _AlbumPhotoFilter.motion && remainingMotion == 0) {
          _photoFilter = _AlbumPhotoFilter.all;
        }
      });
    } on VaultException catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        error.code == 'busy'
            ? '暗室操作正在进行，请稍候'
            : DiagnosticLogService.describeStructuredError(error.code),
        theme: theme,
        icon: Icons.lock_outline_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      final last = vaultStore.lastTransferResult;
      final errorText =
          (last?.errorCode != null && last!.errorCode!.trim().isNotEmpty)
          ? DiagnosticLogService.describeStructuredError(last.errorCode)
          : (last != null && last.message.trim().isNotEmpty
                ? last.message.trim()
                : '移入隐私暗室未完成，原相册已完整保留');
      GlassToast.show(
        context,
        errorText,
        theme: theme,
        icon: Icons.lock_outline_rounded,
      );
    } finally {
      _isVaultBusy = false;
    }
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

  void _toggleReorderMode(AlbumModel album, AdaptivePhotoTheme theme) {
    if (album.photos.length < 2) return;
    HapticsService.instance.trigger(HapticCue.glassSwitch);
    setState(() {
      _isReordering = !_isReordering;
      if (_isReordering) {
        _layoutMode = AlbumLayoutMode.grid;
        _photoFilter = _AlbumPhotoFilter.all;
        _isSelecting = false;
        _selectedPhotoIds.clear();
      }
    });
  }

  void _resetOrderToChronological(AlbumModel album, AdaptivePhotoTheme theme) {
    HapticsService.instance.trigger(HapticCue.glassSwitch);
    widget.libraryStore.resetAlbumPhotoOrderToChronological(album.albumId);
    if (_isReordering) {
      setState(() => _isReordering = false);
    }
    GlassToast.show(
      context,
      '已恢复按拍摄时间排序',
      theme: theme,
      icon: Icons.schedule_rounded,
    );
  }

  void _showTrashUndoBar({
    required ScaffoldMessengerState? messenger,
    required AdaptivePhotoTheme theme,
    required String message,
    required String batchId,
    required double bottomMargin,
  }) {
    if (!mounted) return;
    final BuildContext toastCtx = context;
    var undoRunning = false;
    GlassToast.show(
      toastCtx,
      message,
      theme: theme,
      icon: Icons.delete_outline_rounded,
      duration: const Duration(seconds: 5),
      toastKey: const Key('trash_undo_snackbar'),
      actionKey: const Key('trash_undo_action_btn'),
      actionLabel: '撤销',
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
              if (mounted) {
                GlassToast.show(
                  context,
                  '已撤销删除，恢复 $restored 张照片',
                  theme: theme,
                  icon: Icons.restore_rounded,
                );
              }
            }
          } catch (error) {
            if (mounted) {
              GlassToast.show(
                context,
                _describeTrashFailure(
                  error,
                  fallback: '撤销恢复失败，请稍后重试或前往回收站恢复',
                ),
                theme: theme,
                icon: Icons.error_outline_rounded,
              );
            }
          } finally {
            undoRunning = false;
          }
        }());
      },
    );
  }

  Future<void> _showAlbumBgmSheet(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_pickingAudio) {
      GlassToast.show(
        context,
        '正在读取背景音乐，请稍候…',
        theme: theme,
        icon: Icons.music_note_rounded,
      );
      return;
    }
    final currentTitle = album.hasCustomBgm
        ? (album.bgmTitle?.trim().isNotEmpty == true
            ? album.bgmTitle!.trim()
            : '专属配乐')
        : '默认 · 海浪轻语';

    final choice = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      sheetKey: const Key('album_bgm_sheet'),
      title: '剧场配乐',
      subtitle: '当前：$currentTitle',
      contentPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      maxHeightFactor: 0.72,
      builder: (sheetCtx) {
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_bgm_pick_btn'),
                leading: Icon(
                  Icons.library_music_outlined,
                  color: theme.accent,
                ),
                title: Text(
                  '选择本地音乐',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                subtitle: Text(
                  '支持 MP3 / M4A / FLAC / WAV 等常见音频',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 11.5,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('pick'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_bgm_clear_btn'),
                leading: Icon(
                  Icons.waves_rounded,
                  color: album.hasCustomBgm ? theme.accent : theme.textSecondary,
                ),
                title: Text(
                  '恢复默认海浪音',
                  style: ThemeTypography.bodyStyle(
                    color: album.hasCustomBgm
                        ? theme.textPrimary
                        : theme.textSecondary,
                  ),
                ),
                trailing: album.hasCustomBgm
                    ? null
                    : Text(
                        '使用中',
                        style: ThemeTypography.metaStyle(
                          fontSize: 11.5,
                          color: theme.textSecondary,
                        ),
                      ),
                onTap: () => Navigator.of(sheetCtx).pop('clear'),
              ),
            ],
          ),
        );
      },
    );

    if (!mounted || choice == null) return;
    if (choice == 'pick') {
      if (_pickingAudio) return;
      setState(() => _pickingAudio = true);
      try {
        final res = await MediaImportService.instance.pickAudio();
        final pickedPath = res.path;
        if (!mounted) {
          if (res.status == AudioPickStatus.success &&
              pickedPath != null &&
              pickedPath.isNotEmpty &&
              !widget.libraryStore.containsMediaPath(pickedPath)) {
            unawaited(MediaImportService.instance.deleteLocalFile(pickedPath));
          }
          return;
        }
        if (res.status == AudioPickStatus.cancelled) return;
        if (res.status == AudioPickStatus.success &&
            pickedPath != null &&
            pickedPath.isNotEmpty) {
          if (widget.libraryStore.albumById(album.albumId) == null) {
            if (!widget.libraryStore.containsMediaPath(pickedPath)) {
              unawaited(MediaImportService.instance.deleteLocalFile(pickedPath));
            }
            return;
          }
          final title = res.title?.trim().isNotEmpty == true
              ? res.title!.trim()
              : '专属配乐';
          widget.libraryStore.updateAlbum(
            albumId: album.albumId,
            bgmPath: pickedPath,
            bgmTitle: title,
          );
          V3HapticsBridge.trigger('heart_bloom');
          GlassToast.show(
            context,
            '已设置剧场配乐 · $title',
            theme: theme,
            icon: Icons.music_note_rounded,
          );
        } else {
          GlassToast.show(
            context,
            DiagnosticLogService.describeStructuredError(res.errorCode),
            theme: theme,
            icon: Icons.error_outline_rounded,
          );
        }
      } finally {
        if (mounted) {
          setState(() => _pickingAudio = false);
        } else {
          _pickingAudio = false;
        }
      }
    } else if (choice == 'clear') {
      final latestAlbum = widget.libraryStore.albumById(album.albumId);
      if (latestAlbum != null && latestAlbum.hasCustomBgm) {
        widget.libraryStore.updateAlbum(
          albumId: album.albumId,
          clearBgm: true,
        );
        V3HapticsBridge.trigger('light_tap');
        GlassToast.show(
          context,
          '已恢复默认海浪音',
          theme: theme,
          icon: Icons.waves_rounded,
        );
      }
    }
  }

  Future<void> _moveSelectedPhotos(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedPhotoIds.isEmpty) return;
    final targetId = await showMovePhotosSheet(
      context,
      libraryStore: widget.libraryStore,
      theme: theme,
      excludeAlbumId: album.albumId,
    );
    if (targetId == null || !mounted) return;
    widget.libraryStore.movePhotos(
      fromAlbumId: album.albumId,
      toAlbumId: targetId,
      photoIds: _selectedPhotoIds.toList(growable: false),
    );
    final remainingMotion = widget.libraryStore
        .photosInAlbumFiltered(album.albumId, onlyMotion: true)
        .length;
    setState(() {
      _selectedPhotoIds.clear();
      _isSelecting = false;
      if (_photoFilter == _AlbumPhotoFilter.motion && remainingMotion == 0) {
        _photoFilter = _AlbumPhotoFilter.all;
      }
    });
    _scheduleSyncHeaderPinned();
    V3HapticsBridge.trigger('heart_bloom');
  }

  Future<void> _batchEditSelectedPhotos(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedPhotoIds.isEmpty) return;
    final firstSelected = album.photos
        .where((p) => _selectedPhotoIds.contains(p.id))
        .firstOrNull;
    final result = await showBatchEditPhotosMetaDialog(
      context,
      theme: theme,
      selectedCount: _selectedPhotoIds.length,
      initialDateLabel: firstSelected?.dateLabel,
    );
    if (result == null || !mounted) return;
    if (result.location == null && result.dateLabel == null) {
      GlassToast.show(
        context,
        '未填写地点或日期，已保留当前选区',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    final updated = widget.libraryStore.batchUpdatePhotosMeta(
      albumPhotoIds: <String, List<String>>{
        album.albumId: _selectedPhotoIds.toList(growable: false),
      },
      location: result.location,
      dateLabel: result.dateLabel,
    );
    if (updated <= 0) {
      GlassToast.show(
        context,
        '未修改任何字段，已保留当前选区',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    setState(() {
      _selectedPhotoIds.clear();
      _isSelecting = false;
    });
    V3HapticsBridge.trigger('glass_switch');
    GlassToast.show(
      context,
      '已更新 $updated 张照片信息',
      theme: theme,
      icon: Icons.check_circle_outline_rounded,
    );
  }

  Future<void> _deleteSelectedPhotos(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedPhotoIds.isEmpty) return;
    final count = _selectedPhotoIds.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        backgroundColor: theme.paperFrameBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        title: Text('删除这 $count 张照片？',
            style: TextStyle(color: theme.textPrimary, fontSize: 17)),
        content: Text(
          '它们将移入 30 天回收站，30 天内可随时恢复。',
          style: TextStyle(color: theme.textSecondary, fontSize: 13.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () {
              if (ModalRoute.of(dCtx)?.isCurrent != true) return;
              Navigator.of(dCtx).pop(false);
            },
            child: Text('取消', style: TextStyle(color: theme.textSecondary)),
          ),
          TextButton(
            onPressed: () {
              if (ModalRoute.of(dCtx)?.isCurrent != true) return;
              Navigator.of(dCtx).pop(true);
            },
            child:
                Text('确认删除', style: TextStyle(color: theme.dangerColor)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || _isTrashBusy) return;
    _isTrashBusy = true;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final ids = _selectedPhotoIds.toList(growable: false);
    try {
      final batchId = await widget.libraryStore.softDeletePhotos(
        albumId: album.albumId,
        photoIds: ids,
      );
      if (!mounted) return;
      if (batchId == null) {
        GlassToast.show(
          context,
          '选中照片列表已变化，请重新选择后重试',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      final remainingMotion = widget.libraryStore
          .photosInAlbumFiltered(album.albumId, onlyMotion: true)
          .length;
      setState(() {
        _selectedPhotoIds.clear();
        _isSelecting = false;
        if (_photoFilter == _AlbumPhotoFilter.motion && remainingMotion == 0) {
          _photoFilter = _AlbumPhotoFilter.all;
        }
      });
      _scheduleSyncHeaderPinned();
      V3HapticsBridge.trigger('glass_switch');
      _showTrashUndoBar(
        messenger: messenger,
        theme: theme,
        message: '已将 $count 张照片移入 30 天回收站',
        batchId: batchId,
        bottomMargin: safeBottom + 78,
      );
    } catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        _describeTrashFailure(
          error,
          fallback: '移入回收站失败，原照片已保留，请重试',
        ),
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      _isTrashBusy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _storeListenable,
      builder: (context, _) {
        final album = widget.libraryStore.albumById(widget.albumId);
        final effectiveThemeId = widget.libraryStore.effectiveGalleryTheme();
        if (album == null) {
          final fallbackTheme = AdaptivePhotoTheme.fromGalleryTheme(
            themeId: effectiveThemeId,
            ambientTintEnabled: false,
          );
          return Theme(
            data: _materialThemeFor(fallbackTheme),
            child: AnnotatedRegion<SystemUiOverlayStyle>(
              value: SystemUiOverlayStyle(
                statusBarColor: Colors.transparent,
                statusBarIconBrightness: fallbackTheme.statusBarIconBrightness,
                statusBarBrightness:
                    fallbackTheme.isLight ? Brightness.light : Brightness.dark,
                systemNavigationBarColor: fallbackTheme.surfacePrimary,
                systemNavigationBarIconBrightness:
                    fallbackTheme.statusBarIconBrightness,
              ),
              child: Scaffold(
                backgroundColor: fallbackTheme.surfacePrimary,
                body: Center(
                  child: TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(
                      '该相册已移除，点击返回',
                      style: TextStyle(color: fallbackTheme.textPrimary),
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        final theme = AdaptivePhotoTheme.fromAlbumWithPack(
          album,
          themeId: effectiveThemeId,
          ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
        );

        final int libRev = widget.libraryStore.libraryRevision;
        final int intRev = widget.interactionStore.interactionRevision;
        final bool albumChanged =
            libRev != _cachedLibRev || !identical(album, _cachedAlbumRef);
        final bool interactionChanged = intRev != _cachedIntRev;

        if (albumChanged) {
          _cachedMotionPhotos = List<PhotoItem>.unmodifiable(
            widget.libraryStore.photosInAlbumFiltered(
              album.albumId,
              onlyMotion: true,
            ),
          );
          // 修剪已删除/移出相册的过期 GlobalKey，防止删图后 Map 只增不减。
          if (_itemKeys.isNotEmpty) {
            final liveIds = <String>{for (final p in album.photos) p.id};
            _itemKeys.removeWhere((id, _) => !liveIds.contains(id));
          }
        }
        if (albumChanged || interactionChanged) {
          _cachedFeaturedPhotos = List<PhotoItem>.unmodifiable(
            album.photos.where(
              (p) => widget.interactionStore.isFeaturedPhoto(p.id),
            ),
          );
        }

        final motionPhotos = _cachedMotionPhotos;
        final featuredPhotos = _cachedFeaturedPhotos;
        final motionCount = motionPhotos.length;
        final featuredCount = featuredPhotos.length;
        final effectiveFilter =
            (_photoFilter == _AlbumPhotoFilter.motion && motionCount == 0)
            ? _AlbumPhotoFilter.all
            : _photoFilter;
        if (_photoFilter == _AlbumPhotoFilter.motion && motionCount == 0) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _photoFilter == _AlbumPhotoFilter.motion) {
              setState(() {
                _photoFilter = _AlbumPhotoFilter.all;
                _selectedPhotoIds.clear();
              });
            }
          });
        }
        final List<PhotoItem> filteredPhotos = switch (effectiveFilter) {
          _AlbumPhotoFilter.all => album.photos,
          _AlbumPhotoFilter.featured => featuredPhotos,
          _AlbumPhotoFilter.motion => motionPhotos,
        };
        final bool chapterByDayEnabled = album.chapterByDayEnabled;
        final bool needsChapterRecompute =
            albumChanged ||
            _cachedFilterForChapters != effectiveFilter ||
            (interactionChanged &&
                effectiveFilter == _AlbumPhotoFilter.featured);
        if (needsChapterRecompute) {
          _cachedLibRev = libRev;
          _cachedIntRev = intRev;
          _cachedAlbumRef = album;
          _cachedFilterForChapters = effectiveFilter;
          _cachedDayChapters =
              (chapterByDayEnabled && filteredPhotos.isNotEmpty)
              ? List<AlbumDayChapter>.unmodifiable(
                  AlbumDayChapterBuilder.build(
                    album,
                    photosOverride: filteredPhotos,
                  ),
                )
              : const <AlbumDayChapter>[];
          _cachedDisplayPhotos =
              (chapterByDayEnabled && _cachedDayChapters.isNotEmpty)
              ? List<PhotoItem>.unmodifiable(<PhotoItem>[
                  for (final chapter in _cachedDayChapters) ...chapter.photos,
                ])
              : filteredPhotos;
          if (_chapterKeys.isNotEmpty) {
            final liveChapterKeys = <String>{
              for (final c in _cachedDayChapters) c.dateKey,
            };
            _chapterKeys.removeWhere((k, _) => !liveChapterKeys.contains(k));
          }
        } else {
          _cachedLibRev = libRev;
          _cachedIntRev = intRev;
          _cachedAlbumRef = album;
        }

        final List<AlbumDayChapter> dayChapters = _cachedDayChapters;
        _lastChapters = dayChapters;
        _lastHasPhotosForSticky = album.photos.isNotEmpty;
        if (dayChapters.isEmpty) {
          if (_activeChapterIndex.value != 0) {
            _activeChapterIndex.value = 0;
          }
        } else if (_activeChapterIndex.value >= dayChapters.length) {
          _activeChapterIndex.value = dayChapters.length - 1;
        }
        final List<PhotoItem> displayPhotos = _cachedDisplayPhotos;

        if (album.photos.isEmpty && (_isSelecting || _isHeaderPinned)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final latestAlbum = widget.libraryStore.albumById(widget.albumId);
            final stillEmpty = latestAlbum == null || latestAlbum.photos.isEmpty;
            if (stillEmpty) {
              if (_isSelecting || _isHeaderPinned) {
                setState(() {
                  _isSelecting = false;
                  _selectedPhotoIds.clear();
                  _isHeaderPinned = false;
                });
              }
            } else {
              _syncHeaderPinnedFromPosition();
            }
          });
        } else if (displayPhotos.isEmpty && _isSelecting) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _isSelecting) {
              setState(() {
                _isSelecting = false;
                _selectedPhotoIds.clear();
              });
            }
          });
        } else if (_isHeaderPinned) {
          _scheduleSyncHeaderPinned();
        }
        final safeBottom = MediaQuery.paddingOf(context).bottom;
        final screenSize = MediaQuery.sizeOf(context);
        final heroHeight = (screenSize.height * 0.45).clamp(245.0, 385.0);
        _lastHeroHeight = heroHeight;

        final bool effectivePinned = album.photos.isNotEmpty && _isHeaderPinned;
        final bool useLightStatusBar =
            !effectivePinned && album.coverPhotoOrNull != null;
        return Theme(
          data: _materialThemeFor(theme),
          child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: useLightStatusBar
                ? Brightness.light
                : theme.statusBarIconBrightness,
            statusBarBrightness: useLightStatusBar
                ? Brightness.dark
                : (theme.isLight ? Brightness.light : Brightness.dark),
            systemNavigationBarColor: theme.surfacePrimary,
            systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
          ),
          child: Scaffold(
            backgroundColor: theme.surfacePrimary,
            body: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                Positioned.fill(
                  child: RepaintBoundary(
                    child: Builder(
                      builder: (context) {
                        final bgTheme = AdaptivePhotoTheme.fromAlbumWithPack(
                          album,
                          themeId: effectiveThemeId,
                          ambientTintEnabled:
                              widget.libraryStore.ambientTintEnabled,
                        );
                        return Stack(
                          fit: StackFit.expand,
                          children: <Widget>[
                            SilkShaderCanvas(
                              theme: bgTheme,
                              animate: false,
                              tyndallIntensity: 0.30,
                            ),
                            SurfaceTextureLayer(theme: bgTheme),
                          ],
                        );
                      },
                    ),
                  ),
                ),
                DetentPinchZoomStage<int>(
                  theme: theme,
                  detents: _gridPinchDetents,
                  activeValue: _gridColumns,
                  enabled: _layoutMode == AlbumLayoutMode.grid &&
                      displayPhotos.isNotEmpty &&
                      !_isReordering,
                  soundEnabled: widget.libraryStore.pinchDetentSoundEnabled,
                  dialTopInset: MediaQuery.paddingOf(context).top + 56.0,
                  onDetentChanged: (nextCols) {
                    if (_gridColumns != nextCols && mounted) {
                      setState(() => _gridColumns = nextCols);
                    }
                  },
                  builder: (context, scrollLockListenable, progressListenable) {
                    final List<String> orderedGridIds = displayPhotos
                        .map((p) => p.id)
                        .toList(growable: false);
                    return GridDragSelectRegion(
                      controller: _dragSelectController,
                      enabled: _isSelecting &&
                          _layoutMode == AlbumLayoutMode.grid &&
                          !_isReordering &&
                          displayPhotos.isNotEmpty,
                      orderedItemKeys: orderedGridIds,
                      scrollController: _scrollController,
                      isSelected: (photoId) =>
                          _selectedPhotoIds.contains(photoId),
                      onApplySelection: (photoId, targetSelected) {
                        if (!mounted) return;
                        setState(() {
                          if (targetSelected) {
                            _selectedPhotoIds.add(photoId);
                          } else {
                            _selectedPhotoIds.remove(photoId);
                          }
                        });
                      },
                      child: NotificationListener<ScrollMetricsNotification>(
                        onNotification: (notification) {
                          if (notification.metrics.axis == Axis.vertical) {
                            _scheduleSyncHeaderPinned();
                          }
                          return false;
                        },
                        child: CustomScrollView(
                          controller: _scrollController,
                          scrollCacheExtent: const ScrollCacheExtent.viewport(
                            1.0,
                          ),
                          physics: LockableBouncingScrollPhysics(
                            lockedListenable: scrollLockListenable,
                            secondaryLockedListenable:
                                _dragSelectController.isDraggingListenable,
                            parent: const AlwaysScrollableScrollPhysics(),
                          ),
                          slivers: <Widget>[
                    // 1. 45% 屏高杂志级无框封面海报 + 悬浮玻璃顶栏
                    SliverToBoxAdapter(
                      child: _buildCoverHero(
                        context,
                        album: album,
                        theme: theme,
                        height: heroHeight,
                      ),
                    ),

                    // 2. 封面下方极克制吸顶工具轻栏：画册/网格 + 全部/精选/动态 + 按天分章开关与排序模式切换
                    SliverPersistentHeader(
                      pinned: true,
                      delegate: _AlbumModeHeaderDelegate(
                        album: album,
                        theme: theme,
                        topPadding: MediaQuery.paddingOf(context).top,
                        isPinned: effectivePinned,
                        isSelecting: _isSelecting && displayPhotos.isNotEmpty,
                        isReordering: _isReordering,
                        customOrderEnabled: album.customOrderEnabled,
                        layoutMode: _layoutMode,
                        photoFilter: effectiveFilter,
                        motionCount: motionCount,
                        featuredCount: featuredCount,
                        chapterByDayEnabled: chapterByDayEnabled,
                        dayChapters: dayChapters,
                        activeChapterIndexNotifier: _activeChapterIndex,
                        interactionStore: widget.interactionStore,
                        onBack: () => Navigator.of(context).pop(),
                        onToggleSelecting: displayPhotos.isEmpty
                            ? null
                            : () {
                                V3HapticsBridge.trigger('light_tap');
                                setState(() {
                                  _isReordering = false;
                                  _isSelecting = !_isSelecting;
                                  if (!_isSelecting) _selectedPhotoIds.clear();
                                });
                              },
                        onMoreTap: () => _showAlbumMoreMenu(album, theme),
                        onModeChanged: (mode) {
                          if (_layoutMode != mode) {
                            V3HapticsBridge.trigger('light_tap');
                            setState(() {
                              _layoutMode = mode;
                              if (mode != AlbumLayoutMode.grid) {
                                _isReordering = false;
                              }
                            });
                          }
                        },
                        onFilterChanged: (nextFilter) {
                          if (_photoFilter != nextFilter) {
                            V3HapticsBridge.trigger('light_tap');
                            setState(() {
                              _photoFilter = nextFilter;
                              _selectedPhotoIds.clear();
                              if (nextFilter != _AlbumPhotoFilter.all) {
                                _isReordering = false;
                              }
                            });
                            _scheduleSyncHeaderPinned();
                          }
                        },
                        onToggleChapterByDay: () {
                          HapticsService.instance.trigger(
                            HapticCue.glassSwitch,
                          );
                          widget.libraryStore.setAlbumChapterByDayEnabled(
                            album.albumId,
                            !chapterByDayEnabled,
                          );
                        },
                        onToggleReorder: album.photos.length >= 2
                            ? () => _toggleReorderMode(album, theme)
                            : null,
                        onResetChronological: album.customOrderEnabled
                            ? () => _resetOrderToChronological(album, theme)
                            : null,
                        onOpenChapterToc: dayChapters.length >= 2
                            ? () => _openChapterTocSheet(
                                album,
                                dayChapters,
                                displayPhotos,
                                theme,
                              )
                            : null,
                      ),
                    ),

                    if (_isReordering &&
                        _layoutMode == AlbumLayoutMode.grid &&
                        displayPhotos.length >= 2)
                      SliverToBoxAdapter(
                        child: _buildReorderGuideBanner(album, theme),
                      ),

                    // 3. 内容体：空相册引导 / 空精选提示 / 错落画册流 / 连续段落缩放网格
                    if (album.photos.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        fillOverscroll: false,
                        child: _buildEmptyAlbumState(album, theme),
                      )
                    else if (displayPhotos.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        fillOverscroll: false,
                        child: _buildEmptyFeaturedState(album, theme),
                      )
                    else ...<Widget>[
                      if (_layoutMode == AlbumLayoutMode.editorial)
                        _buildEditorialSliver(
                          album,
                          displayPhotos,
                          dayChapters,
                          theme,
                        )
                      else
                        ..._buildGridSlivers(
                          album,
                          displayPhotos,
                          dayChapters,
                          theme,
                        ),
                      // 4. 极净章末收束留白（剧场入口已收敛至右上角「更多」与「拾光放映室」）
                      SliverToBoxAdapter(
                        child: _buildClosingFooter(album, theme),
                      ),
                      SliverToBoxAdapter(
                        child: SizedBox(
                          height: safeBottom + (_isSelecting ? 104 : 44),
                        ),
                      ),
                    ],
                  ],
                        ),
                      ),
                    );
                  },
                ),

                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: FloatingImportProgressPill(theme: theme),
                ),

                // 固定于安全区上方的悬浮导航栏（吸顶栏接管后由吸顶栏无缝承接操作入口，避免重复与遮挡）
                if (!effectivePinned)
                  Positioned(
                    top: MediaQuery.paddingOf(context).top + 8,
                    left: 16,
                    right: 16,
                    child: _buildTopFloatingNavBar(
                      context,
                      album,
                      theme,
                      canManage: displayPhotos.isNotEmpty,
                    ),
                  ),

                // 多选批量操作底栏
                if (_isSelecting && displayPhotos.isNotEmpty)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: safeBottom + 14,
                    child: _buildSelectionBottomBar(album, theme),
                  ),
              ],
            ),
          ),
        ),
        );
      },
    );
  }

  Widget _buildCoverHero(
    BuildContext context, {
    required AlbumModel album,
    required AdaptivePhotoTheme theme,
    required double height,
  }) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cover = album.coverPhotoOrNull;

    return SizedBox(
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // 全幅高清封面（统一应用非破坏性自定义构图，默认偏上保护人脸不切顶）
          cover != null
              ? AlbumCoverCropImage(
                  album: album,
                  image: PhotoImageProviders.stillForTier(
                    cover.assetPath,
                    tier: PhotoDecodeTier.fullHero,
                    logicalScreenWidth: screenWidth,
                    devicePixelRatio: dpr,
                    isAnimated: cover.isAnimatedImage,
                    sha256: cover.sha256,
                  ),
                )
              : Container(
                  color: theme.surfaceSecondary,
                  child: Center(
                    child: Icon(
                      Icons.photo_album_outlined,
                      size: 48,
                      color: theme.textSecondary,
                    ),
                  ),
                ),

          // 顶部浅压护眼确保按钮清晰
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: MediaQuery.paddingOf(context).top + 68,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    AppTheme.warmScrimDark.withValues(alpha: 0.36),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),

          // 底部 40% 克制暖炭电影压暗，托起清晰白色标题而不漂白照片
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: height * 0.44,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[
                    Colors.transparent,
                    AppTheme.warmScrimDark.withValues(alpha: 0.44),
                    AppTheme.warmScrimDark.withValues(alpha: 0.78),
                  ],
                  stops: const <double>[0.0, 0.48, 1.0],
                ),
              ),
            ),
          ),

          // 底部实体书封接纸圆弧衔接边
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 12,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: theme.canvasBase,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(18),
                ),
              ),
            ),
          ),

          // 封面底部信息 + 宝石播片钮
          Positioned(
            left: 20,
            right: 20,
            bottom: 22,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          if (album.category.trim().isNotEmpty) ...<Widget>[
                            Flexible(
                              flex: 2,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 3.5,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: const Color(0xCC2B2622),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.24),
                                    width: 0.6,
                                  ),
                                ),
                                child: Text(
                                  album.category,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 10.5,
                                    color: Colors.white,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Expanded(
                            flex: 3,
                            child: Text(
                              '${album.date} · ${album.coupleLabel}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 11.5,
                                color: Colors.white.withValues(alpha: 0.86),
                                fontFeatures: ThemeTypography.tabularFigures,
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
                        style: AppTheme.albumTitleStyle.copyWith(
                          fontSize: 27,
                          height: 1.18,
                          letterSpacing: theme.pack.titleLetterSpacing,
                          color: Colors.white,
                          shadows: <Shadow>[
                            Shadow(
                              color: AppTheme.warmScrimDark.withValues(
                                alpha: 0.42,
                              ),
                              blurRadius: 10,
                            ),
                          ],
                        ),
                      ),
                      if (album.subtitle.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 4),
                        Text(
                          album.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.bodyStyle.copyWith(
                            fontSize: 13,
                            color: Colors.white.withValues(alpha: 0.88),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopFloatingNavBar(
    BuildContext context,
    AlbumModel album,
    AdaptivePhotoTheme theme, {
    bool canManage = true,
  }) {
    return Row(
      children: <Widget>[
        _buildHeroCircleAction(
          icon: Icons.arrow_back_ios_new_rounded,
          theme: theme,
          onTap: () => Navigator.of(context).pop(),
        ),
        const Spacer(),
        SpringPressable(
          onTap: () => _addPhotosToThisAlbum(album, theme),
          borderRadius: 999,
          rippleColor: theme.accent,
          child: LiquidGlassContainer(
            theme: theme,
            borderRadius: 999,
            blurSigma: 0,
            enableBlur: false,
            fillColor: theme.glassFillElevated,
            padding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 7,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.add_photo_alternate_outlined,
                  size: 15,
                  color: theme.accent,
                ),
                const SizedBox(width: 4),
                Text(
                  '加图',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: theme.textPrimary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        SpringPressable(
          onTap: canManage
              ? () {
                  V3HapticsBridge.trigger('light_tap');
                  setState(() {
                    _isSelecting = !_isSelecting;
                    if (!_isSelecting) _selectedPhotoIds.clear();
                  });
                }
              : null,
          borderRadius: 999,
          rippleColor: theme.accent,
          child: Opacity(
            opacity: canManage ? 1.0 : 0.42,
            child: LiquidGlassContainer(
              theme: theme,
              borderRadius: 999,
              blurSigma: 0,
              enableBlur: false,
              fillColor: _isSelecting
                  ? theme.accent.withValues(alpha: 0.25)
                  : theme.glassFillElevated,
              padding: const EdgeInsets.symmetric(
                horizontal: 11,
                vertical: 7,
              ),
              child: Text(
                _isSelecting ? '完成' : '管理',
                style: TextStyle(
                  fontSize: 12.5,
                  color: _isSelecting ? theme.accent : theme.textPrimary,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        _buildHeroCircleAction(
          icon: Icons.more_horiz_rounded,
          theme: theme,
          onTap: () => _showAlbumMoreMenu(album, theme),
        ),
      ],
    );
  }

  Widget _buildHeroCircleAction({
    required IconData icon,
    required AdaptivePhotoTheme theme,
    required VoidCallback onTap,
  }) {
    return SpringPressable(
      onTap: onTap,
      borderRadius: 999,
      rippleColor: theme.accent,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 42, minHeight: 42),
        child: Center(
          widthFactor: 1.0,
          heightFactor: 1.0,
          child: LiquidGlassContainer(
            theme: theme,
            borderRadius: 999,
            blurSigma: 0,
            enableBlur: false,
            fillColor: theme.glassFillElevated,
            padding: const EdgeInsets.all(8.5),
            child: Icon(icon, size: 18, color: theme.textPrimary),
          ),
        ),
      ),
    );
  }

  Widget _buildEditorialSliver(
    AlbumModel album,
    List<PhotoItem> photos,
    List<AlbumDayChapter> dayChapters,
    AdaptivePhotoTheme theme,
  ) {
    return DeskAlbumSpreadSliver(
      album: album,
      photos: photos,
      theme: theme,
      libraryStore: widget.libraryStore,
      interactionStore: widget.interactionStore,
      hiddenSourcePhotoId: _hiddenSourcePhotoId,
      isSelecting: _isSelecting,
      selectedPhotoIds: _selectedPhotoIds,
      keyForPhoto: _keyForPhoto,
      dayChapters: album.chapterByDayEnabled && dayChapters.isNotEmpty
          ? dayChapters
          : null,
      keyForChapter: _keyForChapter,
      onEditChapterTitle: (chapter) =>
          _editDayChapterTitle(album, chapter, theme),
      onPhotoTap: (i) {
        final photo = photos[i];
        if (_isSelecting) {
          V3HapticsBridge.trigger('light_tap');
          setState(() {
            if (!_selectedPhotoIds.remove(photo.id)) {
              _selectedPhotoIds.add(photo.id);
            }
          });
        } else {
          _openViewer(album, photos, i);
        }
      },
      onPhotoLongPress: (photo) {
        V3HapticsBridge.trigger('light_tap');
        setState(() {
          _isSelecting = true;
          _selectedPhotoIds.add(photo.id);
        });
      },
    );
  }

  Widget _buildReorderGuideBanner(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
      child: OpticalSurfaceCard(
        key: const Key('album_reorder_guide_banner'),
        theme: theme,
        color: theme.paperFrameBg,
        borderRadius: 14,
        compact: true,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: <Widget>[
            Icon(Icons.drag_indicator_rounded, size: 16, color: theme.accent),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '长按任意照片浮起拖拽，松手即保存自定义顺序',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: theme.textPrimary,
                  fontSize: 11.8,
                ),
              ),
            ),
            if (album.customOrderEnabled) ...<Widget>[
              const SizedBox(width: 6),
              SpringPressable(
                key: const Key('album_reset_chrono_btn'),
                onTap: () => _resetOrderToChronological(album, theme),
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  child: Text(
                    '按时间排序',
                    style: ThemeTypography.metaStyle(
                      color: theme.accent,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(width: 4),
            SpringPressable(
              key: const Key('album_finish_reorder_btn'),
              onTap: () => setState(() => _isReordering = false),
              borderRadius: 999,
              rippleColor: theme.accent,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: theme.controlActiveBg,
                ),
                child: Text(
                  '完成',
                  style: ThemeTypography.metaStyle(
                    color: theme.controlActiveFg,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildGridSlivers(
    AlbumModel album,
    List<PhotoItem> photos,
    List<AlbumDayChapter> dayChapters,
    AdaptivePhotoTheme theme,
  ) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final bool isWideScreen = screenWidth >= 600.0;
    final int effectiveGridCols = isWideScreen
        ? math.min(5, _gridColumns + 1)
        : _gridColumns;
    final double hPad = isWideScreen ? 28.0 : 16.0;

    Widget buildGridTile(PhotoItem photo, int globalIndex) {
      final provider = PhotoImageProviders.sharedGridTile(
        photo.assetPath,
        logicalScreenWidth: screenWidth,
        devicePixelRatio: dpr,
        isAnimated: photo.isAnimatedImage,
        sha256: photo.sha256,
      );
      final isCover = photo.id == album.coverPhotoId;
      final Widget card = GalleryPhotoCard(
        photo: photo,
        provider: provider,
        theme: theme,
        lightweight: true,
        imageAlignment: photo.smartAlignment,
        sourceKey: _keyForPhoto(photo.id),
        hiddenPhotoIdListenable: _hiddenSourcePhotoId,
        borderRadius: 11,
        selectionMode: _isSelecting,
        isSelected: _selectedPhotoIds.contains(photo.id),
        badgeText: isCover ? '封面' : null,
        onTap: () {
          if (_dragSelectController.shouldSuppressTap) return;
          if (_isReordering) return;
          if (_isSelecting) {
            V3HapticsBridge.trigger('light_tap');
            setState(() {
              if (!_selectedPhotoIds.remove(photo.id)) {
                _selectedPhotoIds.add(photo.id);
              }
            });
          } else {
            _openViewer(album, photos, globalIndex);
          }
        },
        onLongPress: _isReordering
            ? null
            : () {
                V3HapticsBridge.trigger('light_tap');
                setState(() {
                  _isSelecting = true;
                  _selectedPhotoIds.add(photo.id);
                });
              },
      );

      if (_isReordering && _photoFilter == _AlbumPhotoFilter.all) {
        final double tileWidth =
            ((screenWidth - hPad * 2 - (effectiveGridCols - 1) * 8.0) /
                    effectiveGridCols)
                .clamp(68.0, 180.0);
        return DragTarget<int>(
          key: Key('album_reorder_target_${photo.id}'),
          onWillAcceptWithDetails: (details) => details.data != globalIndex,
          onAcceptWithDetails: (details) {
            final fromIdx = details.data;
            if (fromIdx == globalIndex) return;
            HapticsService.instance.trigger(HapticCue.magneticSnap);
            widget.libraryStore.reorderAlbumPhotos(
              album.albumId,
              fromIdx,
              globalIndex,
            );
          },
          builder: (context, candidateData, rejectedData) {
            final bool isHovered = candidateData.isNotEmpty;
            return LongPressDraggable<int>(
              key: Key('album_reorder_draggable_${photo.id}'),
              data: globalIndex,
              hapticFeedbackOnStart: true,
              onDragStarted: () =>
                  HapticsService.instance.trigger(HapticCue.lightTap),
              feedback: Material(
                color: Colors.transparent,
                child: Transform.scale(
                  scale: 1.06,
                  child: SizedBox(
                    width: tileWidth,
                    height: tileWidth / 0.92,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(13),
                        boxShadow: theme.opticalCardShadows(elevation: 1.4),
                      ),
                      child: card,
                    ),
                  ),
                ),
              ),
              childWhenDragging: Opacity(
                opacity: 0.28,
                child: card,
              ),
              child: AnimatedContainer(
                duration: AppMotion.quickSwitch,
                curve: AppMotion.switchCurve,
                decoration: isHovered
                    ? BoxDecoration(
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: theme.accent, width: 2.0),
                      )
                    : null,
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    card,
                    Positioned(
                      top: 6,
                      right: 6,
                      child: IgnorePointer(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5.5,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: Colors.black.withValues(alpha: 0.54),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              const Icon(
                                Icons.drag_indicator_rounded,
                                size: 11,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 2),
                              Text(
                                '${globalIndex + 1}',
                                style: ThemeTypography.monoMetaStyle(
                                  fontSize: 9.8,
                                  color: Colors.white,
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
            );
          },
        );
      }

      return GridDragSelectItem(
        controller: _isSelecting ? _dragSelectController : null,
        itemKey: photo.id,
        index: globalIndex,
        child: card,
      );
    }

    if (album.chapterByDayEnabled &&
        dayChapters.isNotEmpty &&
        !_isReordering) {
      final slivers = <Widget>[];
      var offset = 0;
      for (var cIdx = 0; cIdx < dayChapters.length; cIdx++) {
        final chapter = dayChapters[cIdx];
        final int startOffset = offset;
        offset += chapter.photos.length;
        slivers.add(
          SliverToBoxAdapter(
            child: AlbumDayChapterHeader(
              chapter: chapter,
              theme: theme,
              anchorKey: _keyForChapter(chapter.dateKey),
              onEditTitle: (c) => _editDayChapterTitle(album, c, theme),
              horizontalPadding: hPad,
              topPadding: cIdx == 0 ? 14 : 20,
              bottomPadding: 10,
            ),
          ),
        );
        slivers.add(
          SliverPadding(
            padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
            sliver: SliverGrid(
              delegate: SliverChildBuilderDelegate(
                (context, idx) =>
                    buildGridTile(chapter.photos[idx], startOffset + idx),
                childCount: chapter.photos.length,
              ),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: effectiveGridCols,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
                childAspectRatio: 0.92,
              ),
            ),
          ),
        );
      }
      return slivers;
    }

    return <Widget>[
      SliverPadding(
        padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 12),
        sliver: SliverGrid(
          delegate: SliverChildBuilderDelegate(
            (context, index) => buildGridTile(photos[index], index),
            childCount: photos.length,
          ),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: effectiveGridCols,
            crossAxisSpacing: 8,
            mainAxisSpacing: 8,
            childAspectRatio: 0.92,
          ),
        ),
      ),
    ];
  }

  Widget _buildEmptyFeaturedState(AlbumModel album, AdaptivePhotoTheme theme) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: Center(
        child: OpticalRimOverlay(
          theme: theme,
          borderRadius: theme.cardRadius,
          inset: theme.cardBorderWidth,
          child: Container(
            key: const Key('album_featured_empty_state'),
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 22),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(theme.cardRadius),
              color: theme.paperFrameBg,
              border: Border.all(
                color: theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
              boxShadow: theme.opticalCardShadows(compact: true),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(
                  width: 54,
                  height: 54,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: theme.accent.withValues(
                      alpha: theme.isLight ? 0.10 : 0.16,
                    ),
                  ),
                  child: Icon(
                    Icons.auto_awesome_outlined,
                    size: 25,
                    color: theme.accent,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  '这册还没有精选瞬间',
                  textAlign: TextAlign.center,
                  style: AppTheme.chapterQuoteStyle.copyWith(
                    fontSize: 16,
                    color: theme.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '给照片点亮心动、写下悄悄话或录一段留声，都会自动收录到精选里',
                  textAlign: TextAlign.center,
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    fontSize: 12.5,
                    height: 1.45,
                    color: theme.textSecondary,
                  ),
                ),
                const SizedBox(height: 18),
                SpringPressable(
                  key: const Key('album_featured_empty_reset_btn'),
                  onTap: () {
                    V3HapticsBridge.trigger('light_tap');
                    setState(() {
                      _photoFilter = _AlbumPhotoFilter.all;
                      _selectedPhotoIds.clear();
                    });
                    _scheduleSyncHeaderPinned();
                  },
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: theme.controlActiveBg,
                    ),
                    child: Text(
                      '回看全部照片',
                      style: TextStyle(
                        color: theme.controlActiveFg,
                        fontSize: 13.2,
                        fontWeight: FontWeight.w500,
                      ),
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

  Widget _buildEmptyAlbumState(AlbumModel album, AdaptivePhotoTheme theme) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: Center(
        child: Container(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 22),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(theme.cardRadius),
            color: theme.paperFrameBg,
            border: Border.all(color: theme.cardBorderColor),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: theme.subtleShadowColor,
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 58,
                height: 58,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.accent.withValues(
                    alpha: theme.isLight ? 0.10 : 0.16,
                  ),
                ),
                child: Icon(
                  Icons.add_photo_alternate_outlined,
                  size: 28,
                  color: theme.accent,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '这本画册还在等第一帧光影',
                textAlign: TextAlign.center,
                style: AppTheme.chapterQuoteStyle.copyWith(
                  fontSize: 16,
                  color: theme.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '从手机相册多选导入，或者当场拍一张放进来',
                textAlign: TextAlign.center,
                style: AppTheme.secondaryMetaStyle.copyWith(
                  fontSize: 12.5,
                  color: theme.textSecondary,
                ),
              ),
              const SizedBox(height: 18),
              SpringPressable(
                onTap: () => _addPhotosToThisAlbum(album, theme),
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 11,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.controlActiveBg,
                  ),
                  child: Text(
                    '立刻添置照片',
                    style: TextStyle(
                      color: theme.controlActiveFg,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildClosingFooter(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) {
    final closingText = album.closingLine.isNotEmpty
        ? album.closingLine
        : '那天的风与光线，都藏进了这一册里';
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 16, 28, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 24,
            height: 1.0,
            margin: const EdgeInsets.only(bottom: 12),
            color: theme.dividerColor,
          ),
          Text(
            closingText,
            key: const Key('album_closing_line_text'),
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: AppTheme.secondaryMetaStyle.copyWith(
              fontSize: 12.5,
              height: 1.5,
              color: theme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openSelectionMoreMenu(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    V3HapticsBridge.trigger('light_tap');
    final count = _selectedPhotoIds.length;
    final bool canSetCover = count == 1;
    final bool canCompare = count == 2;
    final bool hasSelection = count > 0;
    final action = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      sheetKey: const Key('album_selection_more_sheet'),
      contentPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      maxHeightFactor: 0.78,
      builder: (sheetCtx) {
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ListTile(
                key: const Key('album_compare_btn'),
                leading: Icon(
                  Icons.compare_rounded,
                  color: canCompare
                      ? theme.accent
                      : theme.textSecondary.withValues(alpha: 0.48),
                ),
                title: Text(
                  '双图对比',
                  style: ThemeTypography.bodyStyle(
                    color: canCompare
                        ? theme.textPrimary
                        : theme.textSecondary.withValues(alpha: 0.55),
                    fontWeight: canCompare ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
                subtitle: Text(
                  canCompare ? '同步 5× 放大对比所选 2 张照片' : '请正好选中 2 张照片以开启对比',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop(
                  canCompare ? 'compare' : 'compare_disabled',
                ),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_selection_batch_edit_tile'),
                leading: Icon(
                  Icons.edit_note_rounded,
                  color: hasSelection
                      ? theme.accent
                      : theme.textSecondary.withValues(alpha: 0.48),
                ),
                title: Text(
                  '批量整理',
                  style: ThemeTypography.bodyStyle(
                    color: hasSelection
                        ? theme.textPrimary
                        : theme.textSecondary.withValues(alpha: 0.55),
                  ),
                ),
                subtitle: Text(
                  hasSelection ? '统一修改所选 $count 张照片的地点与日期' : '请先选中至少 1 张照片',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop(
                  hasSelection ? 'batch_edit' : 'none_selected',
                ),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_selection_triage_tile'),
                leading: Icon(Icons.bolt_rounded, color: theme.accent),
                title: Text(
                  '闪电筛图',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                subtitle: Text(
                  '左滑待删 · 右滑保留 · 上滑心动',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('triage'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('album_move_to_vault_btn'),
                leading: Icon(
                  Icons.lock_outline_rounded,
                  color: hasSelection
                      ? theme.accent
                      : theme.textSecondary.withValues(alpha: 0.48),
                ),
                title: Text(
                  '移入隐私暗室',
                  style: ThemeTypography.bodyStyle(
                    color: hasSelection
                        ? theme.textPrimary
                        : theme.textSecondary.withValues(alpha: 0.55),
                  ),
                ),
                subtitle: Text(
                  hasSelection ? '硬件级加密迁移所选 $count 张照片' : '请先选中至少 1 张照片',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop(
                  hasSelection ? 'vault' : 'none_selected',
                ),
              ),
              if (canSetCover) ...<Widget>[
                Divider(height: 1, color: theme.dividerColor),
                ListTile(
                  key: const Key('album_selection_set_cover_tile'),
                  leading: Icon(
                    Icons.photo_album_outlined,
                    color: theme.accent,
                  ),
                  title: Text(
                    '设为封面',
                    style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                  ),
                  onTap: () => Navigator.of(sheetCtx).pop('set_cover'),
                ),
              ],
            ],
          ),
        );
      },
    );

    if (!mounted || action == null) return;
    if (action == 'compare') {
      await _openCompareSelected(album, theme);
    } else if (action == 'compare_disabled') {
      GlassToast.show(
        context,
        '请正好选择 2 张照片以开启双图对比',
        theme: theme,
        icon: Icons.compare_rounded,
      );
    } else if (action == 'none_selected') {
      GlassToast.show(
        context,
        '请先勾选至少 1 张照片',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
    } else if (action == 'batch_edit') {
      await _batchEditSelectedPhotos(album, theme);
    } else if (action == 'triage') {
      await _openQuickTriage(album, theme);
    } else if (action == 'vault') {
      await _moveSelectedPhotosToVault(album, theme);
    } else if (action == 'set_cover' && _selectedPhotoIds.length == 1) {
      widget.libraryStore.setAlbumCover(
        albumId: album.albumId,
        photoId: _selectedPhotoIds.first,
      );
      V3HapticsBridge.trigger('light_tap');
      setState(() {
        _selectedPhotoIds.clear();
        _isSelecting = false;
      });
      GlassToast.show(
        context,
        '已设为「${album.title}」封面',
        theme: theme,
        icon: Icons.check_circle_outline_rounded,
      );
    }
  }

  Future<void> _openCollageForSelected(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedPhotoIds.length < 2 || _selectedPhotoIds.length > 6) return;
    final entries = album.photos
        .where((p) => _selectedPhotoIds.contains(p.id))
        .map((p) => LibraryPhotoEntry(album: album, photo: p))
        .toList(growable: false);
    if (entries.length < 2) return;
    V3HapticsBridge.trigger('light_tap');
    await openEditorialCollageStudioPage(
      context,
      theme: theme,
      libraryStore: widget.libraryStore,
      initialEntries: entries,
    );
  }

  Widget _buildSelectionBottomBar(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) {
    final count = _selectedPhotoIds.length;
    final canCollage = count >= 2 && count <= 6;
    final compact = MediaQuery.sizeOf(context).width <= 350;
    final buttonHPad = compact ? 9.5 : 12.0;
    final buttonFontSize = compact ? 11.8 : 12.5;
    final buttonGap = compact ? 5.0 : 7.0;
    final Color shadowInk = theme.pack.opticalShadowInk;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Container(
        key: const Key('album_selection_bottom_bar'),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 12 : 14,
          vertical: 8,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: theme.glassFillElevated,
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: shadowInk.withValues(alpha: theme.isLight ? 0.08 : 0.30),
              blurRadius: 20,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Row(
            children: <Widget>[
              Text(
                '已选 $count 帧',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: compact ? 11.8 : 12.5,
                  fontWeight: FontWeight.w500,
                  color: theme.textPrimary,
                  fontFeatures: ThemeTypography.tabularFigures,
                ),
              ),
              SizedBox(width: compact ? 6 : 8),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        if (canCollage) ...<Widget>[
                          Semantics(
                            button: true,
                            label: '拼图',
                            child: Tooltip(
                              message: '高定出片拼图',
                              child: SpringPressable(
                                key: const Key('album_selection_collage_btn'),
                                onTap: () =>
                                    _openCollageForSelected(album, theme),
                                borderRadius: 999,
                                rippleColor: theme.accent,
                                child: Container(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: compact ? 8.5 : 10.5,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    color: theme.accent.withValues(
                                      alpha: theme.isLight ? 0.14 : 0.24,
                                    ),
                                    border: Border.all(
                                      color: theme.accent.withValues(alpha: 0.4),
                                      width: theme.cardBorderWidth,
                                    ),
                                  ),
                                  child: Text(
                                    '拼图',
                                    style: TextStyle(
                                      fontSize: buttonFontSize,
                                      fontWeight: FontWeight.w600,
                                      color: theme.accent,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          SizedBox(width: buttonGap),
                        ],
                        Semantics(
                          button: true,
                          label: '移入相册',
                          child: Tooltip(
                            message: '移入相册',
                            child: SpringPressable(
                              key: const Key('album_selection_move_btn'),
                              onTap: count == 0
                                  ? () {}
                                  : () => _moveSelectedPhotos(album, theme),
                              borderRadius: 999,
                              rippleColor: theme.accent,
                              child: Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal: buttonHPad,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: count == 0
                                      ? theme.controlActiveBg
                                          .withValues(alpha: 0.35)
                                      : theme.controlActiveBg,
                                ),
                                child: Text(
                                  '移入相册',
                                  style: TextStyle(
                                    fontSize: buttonFontSize,
                                    fontWeight: FontWeight.w600,
                                    color: theme.controlActiveFg,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(width: buttonGap),
                        Semantics(
                          button: true,
                          label: '删除',
                          child: Tooltip(
                            message: '删除所选照片',
                            child: SpringPressable(
                              key: const Key('album_selection_delete_btn'),
                              onTap: count == 0
                                  ? () {}
                                  : () => _deleteSelectedPhotos(album, theme),
                              borderRadius: 999,
                              rippleColor: theme.dangerColor,
                              child: Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal: buttonHPad,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.dangerColor.withValues(
                                    alpha: count == 0 ? 0.10 : 0.16,
                                  ),
                                ),
                                child: Text(
                                  '删除',
                                  style: TextStyle(
                                    fontSize: buttonFontSize,
                                    fontWeight: FontWeight.w500,
                                    color: count == 0
                                        ? theme.textSecondary
                                        : theme.dangerColor,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(width: buttonGap),
                        Semantics(
                          button: true,
                          label: '更多操作',
                          child: Tooltip(
                            message: '更多操作',
                            child: SpringPressable(
                              key: const Key('album_selection_more_btn'),
                              onTap: () =>
                                  _openSelectionMoreMenu(album, theme),
                              borderRadius: 999,
                              rippleColor: theme.accent,
                              child: Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal: compact ? 9 : 11,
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
                                    Text(
                                      '更多',
                                      style: TextStyle(
                                        fontSize: buttonFontSize,
                                        fontWeight: FontWeight.w500,
                                        color: theme.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(width: 2),
                                    Icon(
                                      Icons.more_horiz_rounded,
                                      size: compact ? 14 : 15,
                                      color: theme.textPrimary,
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
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AlbumModeHeaderDelegate extends SliverPersistentHeaderDelegate {
  _AlbumModeHeaderDelegate({
    required this.album,
    required this.theme,
    required this.topPadding,
    required this.isPinned,
    required this.isSelecting,
    required this.isReordering,
    required this.customOrderEnabled,
    required this.layoutMode,
    required this.photoFilter,
    required this.motionCount,
    required this.featuredCount,
    required this.chapterByDayEnabled,
    required this.dayChapters,
    required this.activeChapterIndexNotifier,
    required this.interactionStore,
    required this.onBack,
    required this.onToggleSelecting,
    required this.onMoreTap,
    required this.onModeChanged,
    required this.onFilterChanged,
    required this.onToggleChapterByDay,
    this.onToggleReorder,
    this.onResetChronological,
    required this.onOpenChapterToc,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme theme;
  final double topPadding;
  final bool isPinned;
  final bool isSelecting;
  final bool isReordering;
  final bool customOrderEnabled;
  final AlbumLayoutMode layoutMode;
  final _AlbumPhotoFilter photoFilter;
  final int motionCount;
  final int featuredCount;
  final bool chapterByDayEnabled;
  final List<AlbumDayChapter> dayChapters;
  final ValueListenable<int> activeChapterIndexNotifier;
  final MemoryInteractionStore interactionStore;
  final VoidCallback onBack;
  final VoidCallback? onToggleSelecting;
  final VoidCallback onMoreTap;
  final ValueChanged<AlbumLayoutMode> onModeChanged;
  final ValueChanged<_AlbumPhotoFilter> onFilterChanged;
  final VoidCallback onToggleChapterByDay;
  final VoidCallback? onToggleReorder;
  final VoidCallback? onResetChronological;
  final VoidCallback? onOpenChapterToc;

  bool get _showSecondaryBar => album.photos.isNotEmpty;

  @override
  double get minExtent =>
      topPadding + (_showSecondaryBar ? 92.0 : 54.0);

  @override
  double get maxExtent =>
      topPadding + (_showSecondaryBar ? 92.0 : 54.0);

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    // 统一采用 isPinned 作为唯一吸顶信号，彻底消除返回键与悬浮导航栏在临界帧的双重重影。
    final bool pinned = isPinned;
    final hasMotion = motionCount > 0;
    final compact = MediaQuery.sizeOf(context).width <= 350;
    final bool showTocButton =
        chapterByDayEnabled && dayChapters.length >= 2 && onOpenChapterToc != null;

    final Widget layoutToggle = LiquidGlassContainer(
      theme: theme,
      borderRadius: 999,
      blurSigma: 0,
      enableBlur: false,
      fillColor: theme.glassFillElevated,
      padding: const EdgeInsets.all(2.5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _buildSegment('画册', AlbumLayoutMode.editorial, compact: compact),
          _buildSegment('网格', AlbumLayoutMode.grid, compact: compact),
        ],
      ),
    );

    final Widget filterToggle = LiquidGlassContainer(
      key: hasMotion
          ? const Key('album_motion_filter_toggle')
          : const Key('album_featured_filter_toggle'),
      theme: theme,
      borderRadius: 999,
      blurSigma: 0,
      enableBlur: false,
      fillColor: theme.glassFillElevated,
      padding: const EdgeInsets.all(2.5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _buildFilterSegment(
            key: const Key('album_filter_all'),
            label: '全部',
            active: photoFilter == _AlbumPhotoFilter.all,
            compact: compact,
            onTap: () => onFilterChanged(_AlbumPhotoFilter.all),
          ),
          _buildFilterSegment(
            key: const Key('album_filter_featured'),
            label: featuredCount > 0 ? '精选 ($featuredCount)' : '精选',
            active: photoFilter == _AlbumPhotoFilter.featured,
            compact: compact,
            onTap: () => onFilterChanged(_AlbumPhotoFilter.featured),
          ),
          if (hasMotion)
            _buildFilterSegment(
              key: const Key('album_filter_motion'),
              label: '动态 ($motionCount)',
              active: photoFilter == _AlbumPhotoFilter.motion,
              showMotionIcon: true,
              compact: compact,
              onTap: () => onFilterChanged(_AlbumPhotoFilter.motion),
            ),
        ],
      ),
    );

    final Widget chapterToggle = SpringPressable(
      key: const Key('album_chapter_toggle'),
      onTap: onToggleChapterByDay,
      borderRadius: 999,
      rippleColor: theme.accent,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 40),
        child: Center(
          widthFactor: 1.0,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 8.5 : 10.5,
              vertical: 5.0,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: chapterByDayEnabled
                  ? theme.controlActiveBg
                  : theme.cardSurfaceBg,
              border: Border.all(
                color: chapterByDayEnabled
                    ? theme.controlActiveBg
                    : theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.view_day_outlined,
                  size: 12,
                  color: chapterByDayEnabled
                      ? theme.controlActiveFg
                      : theme.textSecondary,
                ),
                const SizedBox(width: 4),
                Text(
                  '按天分章',
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.metaStyle(
                    fontSize: compact ? 11.0 : 11.5,
                    fontWeight: chapterByDayEnabled
                        ? FontWeight.w600
                        : FontWeight.w500,
                    color: chapterByDayEnabled
                        ? theme.controlActiveFg
                        : theme.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final Widget bar = MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Container(
        height: minExtent,
        padding: EdgeInsets.fromLTRB(
          compact ? 12 : 16,
          topPadding,
          compact ? 12 : 16,
          0,
        ),
        decoration: BoxDecoration(
          color: pinned
              ? theme.surfacePrimary.withValues(alpha: 0.96)
              : Colors.transparent,
          border: Border(
            bottom: BorderSide(
              color: theme.dividerColor.withValues(alpha: pinned ? 0.65 : 0.24),
              width: 0.5,
            ),
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            // 第 1 行：返回（仅吸顶）+ 画册/网格 + （未吸顶统计 / 吸顶管理与更多），全视口绝不挤缩成蚂蚁字
            SizedBox(
              height: _showSecondaryBar ? 45.0 : 52.0,
              child: Row(
                children: <Widget>[
                  if (pinned)
                    SpringPressable(
                      onTap: onBack,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          widthFactor: 1.0,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Icon(
                              Icons.arrow_back_ios_new_rounded,
                              size: 17,
                              color: theme.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  layoutToggle,
                  const SizedBox(width: 8),
                  if (pinned) ...<Widget>[
                    const Spacer(),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        SpringPressable(
                          onTap: onToggleSelecting,
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 40),
                            child: Center(
                              widthFactor: 1.0,
                              child: Opacity(
                                opacity: onToggleSelecting == null ? 0.42 : 1.0,
                                child: LiquidGlassContainer(
                                  theme: theme,
                                  borderRadius: 999,
                                  blurSigma: 0,
                                  enableBlur: false,
                                  fillColor: isSelecting
                                      ? theme.accent.withValues(alpha: 0.25)
                                      : theme.glassFillElevated,
                                  padding: EdgeInsets.symmetric(
                                    horizontal: compact ? 10 : 12,
                                    vertical: 6,
                                  ),
                                  child: Text(
                                    isSelecting ? '完成' : '管理',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: TextStyle(
                                      fontSize: compact ? 11.8 : 12.2,
                                      color: isSelecting
                                          ? theme.accent
                                          : theme.textPrimary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(width: compact ? 2 : 4),
                        SpringPressable(
                          onTap: onMoreTap,
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 40,
                              minHeight: 40,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              child: LiquidGlassContainer(
                                theme: theme,
                                borderRadius: 999,
                                blurSigma: 0,
                                enableBlur: false,
                                fillColor: theme.glassFillElevated,
                                padding: EdgeInsets.all(compact ? 6.5 : 7.5),
                                child: Icon(
                                  Icons.more_horiz_rounded,
                                  size: 16,
                                  color: theme.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ] else if (_showSecondaryBar) ...<Widget>[
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: ValueListenableBuilder<int>(
                          valueListenable:
                              interactionStore.totalExtraHeartsNotifier,
                          builder: (context, _, _) {
                            final hearts = interactionStore.totalHearts(album);
                            final String text = switch (photoFilter) {
                              _AlbumPhotoFilter.motion => '$motionCount 帧动态',
                              _AlbumPhotoFilter.featured =>
                                '精选 $featuredCount 帧',
                              _AlbumPhotoFilter.all =>
                                '${album.photos.length} 帧 · $hearts 心动',
                            };
                            return Text(
                              text,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.monoMetaStyle(
                                fontSize: compact ? 11.0 : 11.5,
                                color: theme.textSecondary,
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ] else ...<Widget>[
                    const Spacer(),
                    Text(
                      '0 帧',
                      style: ThemeTypography.monoMetaStyle(
                        fontSize: 11.5,
                        color: theme.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            // 第 2 行：筛选胶囊（全部/精选/动态）+ 按天分章开关 + 章节目录胶囊（窄屏自然横滑，保持原始清晰字号）
            if (_showSecondaryBar)
              SizedBox(
                height: 45.0,
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: <Widget>[
                            filterToggle,
                            const SizedBox(width: 8),
                            chapterToggle,
                            if (onToggleReorder != null) ...<Widget>[
                              const SizedBox(width: 8),
                              Semantics(
                                button: true,
                                selected: isReordering || customOrderEnabled,
                                label: customOrderEnabled
                                    ? '自定义顺序，点击管理或恢复按时间排序'
                                    : '拖拽排序',
                                child: SpringPressable(
                                  key: const Key('album_sort_mode_chip'),
                                  onTap: isReordering
                                      ? onToggleReorder
                                      : (customOrderEnabled &&
                                                onResetChronological != null
                                            ? onResetChronological
                                            : onToggleReorder),
                                  borderRadius: 999,
                                  rippleColor: theme.accent,
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minHeight: 40,
                                    ),
                                    child: Center(
                                      widthFactor: 1.0,
                                      child: Container(
                                        padding: EdgeInsets.symmetric(
                                          horizontal: compact ? 8 : 10,
                                          vertical: 5,
                                        ),
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            999,
                                          ),
                                          color: (isReordering ||
                                                  customOrderEnabled)
                                              ? theme.controlActiveBg
                                              : theme.cardSurfaceBg,
                                          border: Border.all(
                                            color: (isReordering ||
                                                    customOrderEnabled)
                                                ? theme.controlActiveBg
                                                : theme.cardBorderColor,
                                            width: theme.cardBorderWidth,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            Icon(
                                              customOrderEnabled &&
                                                      !isReordering
                                                  ? Icons.schedule_rounded
                                                  : Icons
                                                        .drag_indicator_rounded,
                                              size: 12,
                                              color: (isReordering ||
                                                      customOrderEnabled)
                                                  ? theme.controlActiveFg
                                                  : theme.textSecondary,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              isReordering
                                                  ? '完成排序'
                                                  : (customOrderEnabled
                                                        ? '按时间排序'
                                                        : '自定义顺序'),
                                              maxLines: 1,
                                              softWrap: false,
                                              style: ThemeTypography.metaStyle(
                                                fontSize: compact ? 11.0 : 11.5,
                                                fontWeight: (isReordering ||
                                                        customOrderEnabled)
                                                    ? FontWeight.w600
                                                    : FontWeight.w500,
                                                color: (isReordering ||
                                                        customOrderEnabled)
                                                    ? theme.controlActiveFg
                                                    : theme.textPrimary,
                                              ),
                                            ),
                                          ],
                                        ),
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
                    if (showTocButton) ...<Widget>[
                      const SizedBox(width: 6),
                      ValueListenableBuilder<int>(
                        valueListenable: activeChapterIndexNotifier,
                        builder: (context, activeIdx, _) {
                          final safeIdx = activeIdx.clamp(
                            0,
                            dayChapters.length - 1,
                          );
                          final activeChapter = dayChapters[safeIdx];
                          return SpringPressable(
                            key: const Key('album_chapter_toc_btn'),
                            onTap: onOpenChapterToc,
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 40),
                              child: Center(
                                widthFactor: 1.0,
                                child: Container(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: compact ? 8.5 : 10,
                                    vertical: 5.0,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    color: theme.paperFrameBg,
                                    border: Border.all(
                                      color: theme.cardBorderColor,
                                      width: theme.cardBorderWidth,
                                    ),
                                  ),
                                  child: Text(
                                    '${activeChapter.displayTag} ▾',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: ThemeTypography.monoMetaStyle(
                                      color: theme.accent,
                                      fontSize: compact ? 10.8 : 11.4,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 0.4,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
    if (!pinned) return bar;
    return RepaintBoundary(child: bar);
  }

  Widget _buildSegment(
    String label,
    AlbumLayoutMode mode, {
    required bool compact,
  }) {
    final active = layoutMode == mode;
    return GestureDetector(
      onTap: () => onModeChanged(mode),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 9.0 : 12.5,
          vertical: 4.5,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: active ? theme.controlActiveBg : Colors.transparent,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: compact ? 11.2 : 12.2,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: active ? theme.controlActiveFg : theme.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildFilterSegment({
    required Key key,
    required String label,
    required bool active,
    required VoidCallback onTap,
    required bool compact,
    bool showMotionIcon = false,
  }) {
    return GestureDetector(
      key: key,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 7.0 : 9.5,
          vertical: 4.5,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: active ? theme.controlActiveBg : Colors.transparent,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (showMotionIcon) ...<Widget>[
              Icon(
                Icons.motion_photos_on_rounded,
                size: compact ? 10.5 : 11.5,
                color: active ? theme.controlActiveFg : theme.accent,
              ),
              SizedBox(width: compact ? 2 : 3),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: compact ? 11.0 : 11.8,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: active ? theme.controlActiveFg : theme.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(covariant _AlbumModeHeaderDelegate oldDelegate) {
    return oldDelegate.album != album ||
        oldDelegate.topPadding != topPadding ||
        oldDelegate.isPinned != isPinned ||
        oldDelegate.isSelecting != isSelecting ||
        oldDelegate.isReordering != isReordering ||
        oldDelegate.customOrderEnabled != customOrderEnabled ||
        oldDelegate.layoutMode != layoutMode ||
        oldDelegate.photoFilter != photoFilter ||
        oldDelegate.motionCount != motionCount ||
        oldDelegate.featuredCount != featuredCount ||
        oldDelegate.chapterByDayEnabled != chapterByDayEnabled ||
        oldDelegate.dayChapters.length != dayChapters.length ||
        !mapEquals(oldDelegate.album.dayChapterTitles, album.dayChapterTitles) ||
        oldDelegate.theme.pack.id != theme.pack.id ||
        oldDelegate.theme.surfacePrimary != theme.surfacePrimary ||
        oldDelegate.theme.accent != theme.accent ||
        oldDelegate.theme.isLight != theme.isLight;
  }
}
