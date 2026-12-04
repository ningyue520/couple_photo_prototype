import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/media_import_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/photo_warmup_service.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/album_action_sheets.dart';
import '../widgets/create_album_sheet.dart';
import '../widgets/framed_photo_shell.dart';
import '../widgets/gallery_photo_card.dart';
import '../widgets/glass_toast.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/photo_zoom_route.dart';
import '../widgets/silk_shader_canvas.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';
import 'memory_player_page.dart';
import 'photo_viewer_page.dart';

enum AlbumLayoutMode { editorial, grid }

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

  AlbumLayoutMode _layoutMode = AlbumLayoutMode.editorial;
  bool _onlyMotionFilter = false;
  final ValueNotifier<double> _scrollRatio = ValueNotifier<double>(0.0);
  double _lastHeroHeight = 320.0;
  bool _isHeaderPinned = false;
  bool _isSelecting = false;
  final Set<String> _selectedPhotoIds = <String>{};

  @override
  void initState() {
    super.initState();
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
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    _scrollRatio.dispose();
    _hiddenSourcePhotoId.dispose();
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
    final records = await showImportPhotosSheet(
      context,
      theme: theme,
      spaceSaver: widget.libraryStore.spaceSaverEnabled,
    );
    if (records.isEmpty || !mounted) return;
    final store = widget.libraryStore;
    await store.addPhotosToAlbum(album.albumId, records);
    if (mounted && await saveImportedPhotos(context, store, records)) {
      V3HapticsBridge.trigger('heart_bloom');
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
        logicalScreenWidth:
            _layoutMode == AlbumLayoutMode.editorial ? screenWidth : screenWidth / 3,
        devicePixelRatio: dpr,
        isAnimated: p.isAnimatedImage,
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
                theme: AdaptivePhotoTheme.fromPhoto(
                  entry.photo,
                  atmosphere: widget.libraryStore.themeAtmosphere,
                ),
              );
            },
            onRequestMovePhoto: (ctx, entry) async {
              final targetId = await showMovePhotosSheet(
                ctx,
                libraryStore: widget.libraryStore,
                theme: AdaptivePhotoTheme.fromPhoto(
                  entry.photo,
                  atmosphere: widget.libraryStore.themeAtmosphere,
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
        theme: AdaptivePhotoTheme.fromAlbum(
          album,
          atmosphere: widget.libraryStore.themeAtmosphere,
        ),
        icon: Icons.photo_library_outlined,
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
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
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        final maxSheetHeight =
            (MediaQuery.sizeOf(sheetCtx).height * 0.85).clamp(240.0, 560.0);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxSheetHeight),
              child: LiquidGlassContainer(
                theme: theme,
                fillColor: theme.glassFillElevated,
                borderRadius: 24,
                blurSigma: 12,
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      ListTile(
                        leading: Icon(Icons.edit_outlined, color: theme.accent),
                        title: Text('编辑相册名称 / 分类 / 封面',
                            style: TextStyle(color: theme.textPrimary)),
                        onTap: () => Navigator.of(sheetCtx).pop('edit'),
                      ),
                      Divider(height: 1, color: theme.dividerColor),
                      ListTile(
                        key: const Key('album_more_bgm_tile'),
                        leading:
                            Icon(Icons.music_note_rounded, color: theme.accent),
                        title: Text('剧场配乐',
                            style: TextStyle(color: theme.textPrimary)),
                        subtitle: Text(
                          album.hasCustomBgm
                              ? (album.bgmTitle?.trim().isNotEmpty == true
                                  ? album.bgmTitle!.trim()
                                  : '专属配乐')
                              : '默认 · 海浪轻语',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.textSecondary,
                          ),
                        ),
                        onTap: () => Navigator.of(sheetCtx).pop('bgm'),
                      ),
                      Divider(height: 1, color: theme.dividerColor),
                      ListTile(
                        leading: Icon(Icons.play_circle_outline_rounded,
                            color: theme.accent),
                        title: Text('播放这本相册的回忆影片',
                            style: TextStyle(color: theme.textPrimary)),
                        onTap: () => Navigator.of(sheetCtx).pop('play'),
                      ),
                      Divider(height: 1, color: theme.dividerColor),
                      ListTile(
                        leading: Icon(Icons.checklist_rounded,
                            color: theme.accent),
                        title: Text('批量管理相册内照片',
                            style: TextStyle(color: theme.textPrimary)),
                        onTap: () => Navigator.of(sheetCtx).pop('select'),
                      ),
                      Divider(height: 1, color: theme.dividerColor),
                      ListTile(
                        leading: Icon(Icons.delete_outline_rounded,
                            color: theme.dangerColor),
                        title: Text('删除整本相册',
                            style: TextStyle(color: theme.dangerColor)),
                        onTap: () => Navigator.of(sheetCtx).pop('delete'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );

    if (!mounted) return;
    if (action == 'edit') {
      await showCreateOrEditAlbumSheet(
        context,
        libraryStore: widget.libraryStore,
        theme: theme,
        existingAlbum: album,
      );
    } else if (action == 'bgm') {
      await _showAlbumBgmSheet(album, theme);
    } else if (action == 'play') {
      await _playMemory(album);
    } else if (action == 'select') {
      setState(() {
        _isSelecting = true;
        _selectedPhotoIds.clear();
      });
    } else if (action == 'delete') {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (dCtx) => AlertDialog(
          backgroundColor: theme.surfaceSecondary,
          title: Text('删除「${album.title}」？',
              style: TextStyle(color: theme.textPrimary, fontSize: 17)),
          content: Text(
            '相册内 ${album.photos.length} 帧记录也将一并从本地移除。',
            style: TextStyle(color: theme.textSecondary, fontSize: 13.5),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dCtx).pop(false),
              child: Text('取消', style: TextStyle(color: theme.textSecondary)),
            ),
            TextButton(
              onPressed: () => Navigator.of(dCtx).pop(true),
              child: Text('删除',
                  style: TextStyle(color: theme.dangerColor)),
            ),
          ],
        ),
      );
      if (confirm == true && mounted) {
        final removed = await performAlbumDeletion(
          context,
          widget.libraryStore,
          () => widget.libraryStore.deleteAlbum(album.albumId),
        );
        if (removed && mounted) {
          Navigator.of(context).pop();
        }
      }
    }
  }

  Future<void> _showAlbumBgmSheet(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    final currentTitle = album.hasCustomBgm
        ? (album.bgmTitle?.trim().isNotEmpty == true
            ? album.bgmTitle!.trim()
            : '专属配乐')
        : '默认 · 海浪轻语';

    final choice = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        final maxSheetHeight =
            (MediaQuery.sizeOf(sheetCtx).height * 0.85).clamp(240.0, 520.0);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxSheetHeight),
              child: LiquidGlassContainer(
                key: const Key('album_bgm_sheet'),
                theme: theme,
                fillColor: theme.glassFillElevated,
                borderRadius: 24,
                blurSigma: 12,
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 6, 20, 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              '剧场配乐',
                              style: AppTheme.chapterQuoteStyle.copyWith(
                                fontSize: 16,
                                color: theme.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '当前：$currentTitle',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 12,
                                color: theme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Divider(height: 1, color: theme.dividerColor),
                      ListTile(
                        key: const Key('album_bgm_pick_btn'),
                        leading: Icon(
                          Icons.library_music_outlined,
                          color: theme.accent,
                        ),
                        title: Text(
                          '选择本地音乐',
                          style: TextStyle(color: theme.textPrimary),
                        ),
                        subtitle: Text(
                          '支持 MP3 / M4A / FLAC / WAV 等常见音频',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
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
                          color: album.hasCustomBgm
                              ? theme.accent
                              : theme.textSecondary,
                        ),
                        title: Text(
                          '恢复默认海浪音',
                          style: TextStyle(
                            color: album.hasCustomBgm
                                ? theme.textPrimary
                                : theme.textSecondary,
                          ),
                        ),
                        trailing: album.hasCustomBgm
                            ? null
                            : Text(
                                '使用中',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: theme.textSecondary,
                                ),
                              ),
                        onTap: () => Navigator.of(sheetCtx).pop('clear'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );

    if (!mounted || choice == null) return;
    if (choice == 'pick') {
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
      if (_onlyMotionFilter && remainingMotion == 0) {
        _onlyMotionFilter = false;
      }
    });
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
    final updated = widget.libraryStore.batchUpdatePhotosMeta(
      albumPhotoIds: <String, List<String>>{
        album.albumId: _selectedPhotoIds.toList(growable: false),
      },
      location: result.location,
      dateLabel: result.dateLabel,
    );
    setState(() {
      _selectedPhotoIds.clear();
      _isSelecting = false;
    });
    if (updated > 0) {
      V3HapticsBridge.trigger('glass_switch');
      GlassToast.show(
        context,
        '已更新 $updated 张照片信息',
        theme: theme,
        icon: Icons.check_circle_outline_rounded,
      );
    }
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
        backgroundColor: theme.surfaceSecondary,
        title: Text('删除这 $count 张照片？',
            style: TextStyle(color: theme.textPrimary, fontSize: 17)),
        content: Text(
          '它们将从当前相册中永久移除。',
          style: TextStyle(color: theme.textSecondary, fontSize: 13.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dCtx).pop(false),
            child: Text('取消', style: TextStyle(color: theme.textSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dCtx).pop(true),
            child:
                Text('确认删除', style: TextStyle(color: theme.dangerColor)),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final removed = await performAlbumDeletion(
      context,
      widget.libraryStore,
      () => widget.libraryStore.deletePhotos(
        albumId: album.albumId,
        photoIds: _selectedPhotoIds.toList(growable: false),
      ),
    );
    if (removed && mounted) {
      final remainingMotion = widget.libraryStore
          .photosInAlbumFiltered(album.albumId, onlyMotion: true)
          .length;
      setState(() {
        _selectedPhotoIds.clear();
        _isSelecting = false;
        if (_onlyMotionFilter && remainingMotion == 0) {
          _onlyMotionFilter = false;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.libraryStore,
      builder: (context, _) {
        final album = widget.libraryStore.albumById(widget.albumId);
        if (album == null) {
          return Scaffold(
            backgroundColor: AdaptivePhotoTheme.fallbackDark.surfacePrimary,
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('该相册已移除，点击返回'),
              ),
            ),
          );
        }

        final effectiveThemeId =
            widget.libraryStore.themeAtmosphere == ThemeAtmosphere.velvetDark
            ? GalleryThemeId.eveningCinema
            : widget.libraryStore.galleryTheme;
        final theme = AdaptivePhotoTheme.fromAlbumWithPack(
          album,
          themeId: effectiveThemeId,
          ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
        );
        final motionPhotos = widget.libraryStore.photosInAlbumFiltered(
          album.albumId,
          onlyMotion: true,
        );
        final motionCount = motionPhotos.length;
        final effectiveOnlyMotion = _onlyMotionFilter && motionCount > 0;
        if (_onlyMotionFilter && motionCount == 0) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _onlyMotionFilter) {
              setState(() {
                _onlyMotionFilter = false;
                _selectedPhotoIds.clear();
              });
            }
          });
        }
        final displayPhotos = effectiveOnlyMotion ? motionPhotos : album.photos;
        const tilt = Offset.zero;
        final safeBottom = MediaQuery.paddingOf(context).bottom;
        final screenSize = MediaQuery.sizeOf(context);
        final heroHeight = (screenSize.height * 0.45).clamp(245.0, 385.0);
        _lastHeroHeight = heroHeight;

        final bool useLightStatusBar =
            !_isHeaderPinned && album.coverPhotoOrNull != null;
        return AnnotatedRegion<SystemUiOverlayStyle>(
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
                    child: ValueListenableBuilder<double>(
                      valueListenable: _scrollRatio,
                      builder: (context, ratio, _) {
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
                CustomScrollView(
                  controller: _scrollController,
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  slivers: <Widget>[
                    // 1. 45% 屏高杂志级无框封面海报 + 悬浮玻璃顶栏
                    SliverToBoxAdapter(
                      child: _buildCoverHero(
                        context,
                        album: album,
                        theme: theme,
                        tilt: tilt,
                        height: heroHeight,
                      ),
                    ),

                    // 2. 封面下方极克制吸顶「画册 | 网格」与按需「全部 | 动态」切换栏（安全避让状态栏）
                    SliverPersistentHeader(
                      pinned: true,
                      delegate: _AlbumModeHeaderDelegate(
                        album: album,
                        theme: theme,
                        topPadding: MediaQuery.paddingOf(context).top,
                        isPinned: _isHeaderPinned,
                        isSelecting: _isSelecting,
                        layoutMode: _layoutMode,
                        motionCount: motionCount,
                        onlyMotionFilter: effectiveOnlyMotion,
                        interactionStore: widget.interactionStore,
                        onBack: () => Navigator.of(context).pop(),
                        onToggleSelecting: () {
                          V3HapticsBridge.trigger('light_tap');
                          setState(() {
                            _isSelecting = !_isSelecting;
                            if (!_isSelecting) _selectedPhotoIds.clear();
                          });
                        },
                        onMoreTap: () => _showAlbumMoreMenu(album, theme),
                        onModeChanged: (mode) {
                          if (_layoutMode != mode) {
                            V3HapticsBridge.trigger('light_tap');
                            setState(() => _layoutMode = mode);
                          }
                        },
                        onOnlyMotionChanged: (onlyMotion) {
                          if (_onlyMotionFilter != onlyMotion) {
                            V3HapticsBridge.trigger('light_tap');
                            setState(() {
                              _onlyMotionFilter = onlyMotion;
                              _selectedPhotoIds.clear();
                            });
                          }
                        },
                      ),
                    ),

                    // 3. 内容体：空引导 / 错落画册流 / 三列网格
                    if (displayPhotos.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        fillOverscroll: false,
                        child: _buildEmptyAlbumState(album, theme),
                      )
                    else ...<Widget>[
                      if (_layoutMode == AlbumLayoutMode.editorial)
                        _buildEditorialSliver(album, displayPhotos, theme)
                      else
                        _buildGridSliver(album, displayPhotos, theme),
                      // 4. 浪漫章末收束与播放回忆邀请
                      SliverToBoxAdapter(
                        child: _buildClosingFooter(album, theme, tilt),
                      ),
                      SliverToBoxAdapter(
                        child: SizedBox(
                          height: safeBottom + (_isSelecting ? 104 : 44),
                        ),
                      ),
                    ],
                  ],
                ),

                // 固定于安全区上方的悬浮导航栏（吸顶栏接管后由吸顶栏无缝承接操作入口，避免重复与遮挡）
                if (!_isHeaderPinned)
                  Positioned(
                    top: MediaQuery.paddingOf(context).top + 8,
                    left: 16,
                    right: 16,
                    child: _buildTopFloatingNavBar(context, album, theme),
                  ),

                // 多选批量操作底栏
                if (_isSelecting)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: safeBottom + 14,
                    child: _buildSelectionBottomBar(album, theme),
                  ),
              ],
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
    required Offset tilt,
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
          // 全幅高清封面（偏上构图保护人脸不切顶，彻底消除浅色漂白）
          cover != null
              ? Image(
                  image: PhotoImageProviders.stillForTier(
                    cover.assetPath,
                    tier: PhotoDecodeTier.fullHero,
                    logicalScreenWidth: screenWidth,
                    devicePixelRatio: dpr,
                    isAnimated: cover.isAnimatedImage,
                  ),
                  fit: BoxFit.cover,
                  alignment: const Alignment(0, -0.22),
                  gaplessPlayback: true,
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
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: AppTheme.warmScrimDark.withValues(
                                alpha: 0.52,
                              ),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.28),
                                width: 0.6,
                              ),
                            ),
                            child: Text(
                              album.category,
                              style: const TextStyle(
                                fontSize: 10.5,
                                color: Colors.white,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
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
                const SizedBox(width: 14),
                JewelPlayButton(
                  size: 52,
                  tilt: tilt,
                  theme: theme,
                  accentColor: theme.accent,
                  semanticLabel: '播放回忆',
                  onPressed: () => _playMemory(album),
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
    AdaptivePhotoTheme theme,
  ) {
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
          onTap: () {
            V3HapticsBridge.trigger('light_tap');
            setState(() {
              _isSelecting = !_isSelecting;
              if (!_isSelecting) _selectedPhotoIds.clear();
            });
          },
          borderRadius: 999,
          rippleColor: theme.accent,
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
      child: LiquidGlassContainer(
        theme: theme,
        borderRadius: 999,
        blurSigma: 0,
        enableBlur: false,
        fillColor: theme.glassFillElevated,
        padding: const EdgeInsets.all(8),
        child: Icon(icon, size: 18, color: theme.textPrimary),
      ),
    );
  }

  double _aspectRatioForHint(String hint) {
    final parsed = double.tryParse(hint);
    if (parsed != null && parsed > 0.3 && parsed < 3.0) return parsed;
    switch (hint) {
      case 'landscape':
        return 1.38;
      case 'square':
        return 1.0;
      case 'portrait':
      default:
        return 0.78;
    }
  }

  Widget _buildEditorialSliver(
    AlbumModel album,
    List<PhotoItem> photos,
    AdaptivePhotoTheme theme,
  ) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final chapterStarts = <int>{};
    final photoIndices = <String, int>{};
    String lastChapterTag = '';

    for (var i = 0; i < photos.length; i++) {
      final photo = photos[i];
      photoIndices[photo.id] = i;
      if (photo.chapterTag.isNotEmpty && photo.chapterTag != lastChapterTag) {
        lastChapterTag = photo.chapterTag;
        chapterStarts.add(i);
      }
    }

    Widget buildPhoto(int i) {
      final photo = photos[i];
      final ratio = _aspectRatioForHint(photo.aspectHint).clamp(0.65, 1.65);
      final isLandscape = ratio >= 1.05;
      final horizontalPad = isLandscape ? 16.0 : 18.0;
      final widthFraction = isLandscape ? 1.0 : 0.84;
      final alignLeft = isLandscape || i.isEven;
      final isCover = photo.id == album.coverPhotoId;
      final isRecentlyAdded = widget.libraryStore.isRecentlyAddedPhoto(photo.id);
      final frameIndexStr = (i + 1).toString().padLeft(2, '0');

      final provider = PhotoImageProviders.stillForTier(
        photo.assetPath,
        tier: PhotoDecodeTier.editorialCard,
        logicalScreenWidth: screenWidth * widthFraction,
        devicePixelRatio: dpr,
        isAnimated: photo.isAnimatedImage,
      );

      Widget itemBlock = Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalPad,
          0,
          horizontalPad,
          28,
        ),
        child: Align(
          alignment: alignLeft ? Alignment.centerLeft : Alignment.centerRight,
          child: FractionallySizedBox(
            widthFactor: widthFraction,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                FramedPhotoShell(
                  theme: theme,
                  compact: true,
                  borderRadius: theme.cardRadius,
                  photoRadius: theme.photoRadius,
                  frameIndexLabel: frameIndexStr,
                  child: GalleryPhotoCard(
                    photo: photo,
                    provider: provider,
                    theme: theme,
                    sourceKey: _keyForPhoto(photo.id),
                    hiddenPhotoIdListenable: _hiddenSourcePhotoId,
                    borderRadius: theme.photoRadius,
                    aspectRatio: ratio,
                    selectionMode: _isSelecting,
                    isSelected: _selectedPhotoIds.contains(photo.id),
                    badgeText: isCover ? '封面' : null,
                    onTap: () {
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
                    onLongPress: () {
                      V3HapticsBridge.trigger('light_tap');
                      setState(() {
                        _isSelecting = true;
                        _selectedPhotoIds.add(photo.id);
                      });
                    },
                  ),
                ),
                const SizedBox(height: 10),
                // 元信息正下方横排，等宽衬线序号 + 地点时间
                Row(
                  children: <Widget>[
                    Text(
                      frameIndexStr,
                      style: ThemeTypography.numeralStyle(
                        color: theme.accent,
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '${photo.timeLabel} · ${photo.location}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.secondaryMetaStyle.copyWith(
                          fontSize: 12,
                          color: theme.textSecondary,
                          fontFeatures: ThemeTypography.tabularFigures,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ValueListenableBuilder<int>(
                      valueListenable: widget.interactionStore
                          .extraHeartListenableFor(photo.id),
                      builder: (context, extra, _) {
                        final total = photo.initialHearts + extra;
                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.favorite_rounded,
                              size: 12,
                              color: theme.accent,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              '$total',
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 11.5,
                                color: theme.textSecondary,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
                if (photo.caption.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 5),
                  Text(
                    photo.caption,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.bodyStyle.copyWith(
                      fontSize: 14.5,
                      height: 1.5,
                      color: theme.textPrimary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );

      if (isRecentlyAdded) {
        itemBlock = TweenAnimationBuilder<double>(
          key: ValueKey<String>('editorial_in_${photo.id}'),
          tween: Tween<double>(begin: 0.93, end: 1.0),
          duration: Duration(milliseconds: 280 + (i % 4) * 45),
          curve: Curves.easeOutBack,
          builder: (context, val, child) => Opacity(
            opacity: ((val - 0.93) / 0.07).clamp(0.2, 1.0),
            child: Transform.scale(scale: val, child: child),
          ),
          child: itemBlock,
        );
      }

      return Column(
        key: ValueKey<String>(photo.id),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (chapterStarts.contains(i))
            Padding(
              padding: EdgeInsets.fromLTRB(20, i == 0 ? 18 : 34, 20, 14),
              child: _buildChapterHeading(
                eyebrow: photo.chapterTag,
                quote: photo.chapterNote.isNotEmpty
                    ? photo.chapterNote
                    : photo.caption,
                theme: theme,
              ),
            )
          else if (i == 0)
            const SizedBox(height: 16),
          itemBlock,
        ],
      );
    }

    return SliverList.builder(
      itemCount: photos.length,
      itemBuilder: (_, index) => buildPhoto(index),
      findChildIndexCallback: (key) =>
          key is ValueKey<String> ? photoIndices[key.value] : null,
    );
  }

  Widget _buildChapterHeading({
    required String eyebrow,
    required String quote,
    required AdaptivePhotoTheme theme,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Container(
              width: 18,
              height: 1.2,
              color: theme.accent,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                eyebrow,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.secondaryMetaStyle.copyWith(
                  fontSize: 12,
                  letterSpacing: 1.4,
                  color: theme.accent,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
        if (quote.isNotEmpty) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            quote,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTheme.chapterQuoteStyle.copyWith(
              fontSize: 17,
              color: theme.textPrimary,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildGridSliver(
    AlbumModel album,
    List<PhotoItem> photos,
    AdaptivePhotoTheme theme,
  ) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      sliver: SliverGrid(
        delegate: SliverChildBuilderDelegate(
          (context, index) {
            final photo = photos[index];
            final provider = PhotoImageProviders.stillForTier(
              photo.assetPath,
              tier: PhotoDecodeTier.microGrid,
              logicalScreenWidth: screenWidth / 3,
              devicePixelRatio: dpr,
              isAnimated: photo.isAnimatedImage,
            );
            final isCover = photo.id == album.coverPhotoId;
            return GalleryPhotoCard(
              photo: photo,
              provider: provider,
              theme: theme,
              lightweight: true,
              sourceKey: _keyForPhoto(photo.id),
              hiddenPhotoIdListenable: _hiddenSourcePhotoId,
              borderRadius: 11,
              selectionMode: _isSelecting,
              isSelected: _selectedPhotoIds.contains(photo.id),
              badgeText: isCover ? '封面' : null,
              onTap: () {
                if (_isSelecting) {
                  V3HapticsBridge.trigger('light_tap');
                  setState(() {
                    if (!_selectedPhotoIds.remove(photo.id)) {
                      _selectedPhotoIds.add(photo.id);
                    }
                  });
                } else {
                  _openViewer(album, photos, index);
                }
              },
              onLongPress: () {
                V3HapticsBridge.trigger('light_tap');
                setState(() {
                  _isSelecting = true;
                  _selectedPhotoIds.add(photo.id);
                });
              },
            );
          },
          childCount: photos.length,
        ),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          crossAxisSpacing: 8,
          mainAxisSpacing: 8,
          childAspectRatio: 0.92,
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
    Offset tilt,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 10),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(theme.cardRadius),
          color: theme.paperFrameBg,
          border: Border.all(color: theme.cardBorderColor),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: theme.subtleShadowColor,
              blurRadius: 20,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 22),
        child: Column(
          children: <Widget>[
            Container(
              width: 28,
              height: 1.5,
              margin: const EdgeInsets.only(bottom: 14),
              color: theme.accent.withValues(alpha: 0.45),
            ),
            Text(
              album.closingLine.isNotEmpty
                  ? album.closingLine
                  : '那天的风与光线，都藏进了这一册里',
              textAlign: TextAlign.center,
              style: AppTheme.chapterQuoteStyle.copyWith(
                fontSize: 15.5,
                color: theme.textPrimary,
              ),
            ),
            const SizedBox(height: 14),
            SpringPressable(
              onTap: () => _playMemory(album),
              borderRadius: 999,
              rippleColor: theme.accent,
              feedbackStyle: SpringFeedbackStyle.ritual,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: theme.controlActiveBg,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(Icons.play_arrow_rounded,
                        size: 18, color: theme.controlActiveFg),
                    const SizedBox(width: 4),
                    Text(
                      '开启双模式回忆剧场',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: theme.controlActiveFg,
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

  Widget _buildSelectionBottomBar(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) {
    final count = _selectedPhotoIds.length;
    final compact = MediaQuery.sizeOf(context).width <= 350;
    final buttonHPad = compact ? 7.5 : 10.0;
    final buttonFontSize = compact ? 11.5 : 12.0;
    final buttonGap = compact ? 4.0 : 6.0;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: LiquidGlassContainer(
        theme: theme,
        borderRadius: 999,
        blurSigma: 12,
        fillColor: theme.glassFillElevated,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 14,
          vertical: 8,
        ),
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
                      if (count == 1) ...<Widget>[
                        SpringPressable(
                          onTap: () {
                            widget.libraryStore.setAlbumCover(
                              albumId: album.albumId,
                              photoId: _selectedPhotoIds.first,
                            );
                            V3HapticsBridge.trigger('light_tap');
                            setState(() {
                              _selectedPhotoIds.clear();
                              _isSelecting = false;
                            });
                          },
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: buttonHPad,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.accent.withValues(alpha: 0.18),
                            ),
                            child: Text(
                              '设为封面',
                              style: TextStyle(
                                fontSize: buttonFontSize,
                                color: theme.accent,
                              ),
                            ),
                          ),
                        ),
                        SizedBox(width: buttonGap),
                      ],
                      SpringPressable(
                        onTap: count == 0
                            ? () {}
                            : () => _batchEditSelectedPhotos(album, theme),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: buttonHPad,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.cardSurfaceBg,
                            border: Border.all(color: theme.cardBorderColor),
                          ),
                          child: Text(
                            '整理',
                            style: TextStyle(
                              fontSize: buttonFontSize,
                              color: count == 0
                                  ? theme.textSecondary
                                  : theme.textPrimary,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: buttonGap),
                      SpringPressable(
                        onTap: count == 0
                            ? () {}
                            : () => _moveSelectedPhotos(album, theme),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 8.5 : 11,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: count == 0
                                ? theme.controlActiveBg.withValues(alpha: 0.35)
                                : theme.controlActiveBg,
                          ),
                          child: Text(
                            '移动',
                            style: TextStyle(
                              fontSize: compact ? 11.5 : 12.5,
                              fontWeight: FontWeight.w600,
                              color: theme.controlActiveFg,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: buttonGap),
                      SpringPressable(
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
                            color: theme.dangerColor
                                .withValues(alpha: count == 0 ? 0.12 : 0.2),
                          ),
                          child: Text(
                            '删除',
                            style: TextStyle(
                              fontSize: compact ? 11.5 : 12.5,
                              color: count == 0
                                  ? theme.textSecondary
                                  : theme.dangerColor,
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
    required this.layoutMode,
    required this.motionCount,
    required this.onlyMotionFilter,
    required this.interactionStore,
    required this.onBack,
    required this.onToggleSelecting,
    required this.onMoreTap,
    required this.onModeChanged,
    required this.onOnlyMotionChanged,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme theme;
  final double topPadding;
  final bool isPinned;
  final bool isSelecting;
  final AlbumLayoutMode layoutMode;
  final int motionCount;
  final bool onlyMotionFilter;
  final MemoryInteractionStore interactionStore;
  final VoidCallback onBack;
  final VoidCallback onToggleSelecting;
  final VoidCallback onMoreTap;
  final ValueChanged<AlbumLayoutMode> onModeChanged;
  final ValueChanged<bool> onOnlyMotionChanged;

  @override
  double get minExtent => topPadding + 54;

  @override
  double get maxExtent => topPadding + 54;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final pinned = isPinned || overlapsContent || shrinkOffset > 0;
    final hasMotion = motionCount > 0;
    final compact = MediaQuery.sizeOf(context).width <= 350;
    final Widget layoutToggle = LiquidGlassContainer(
      theme: theme,
      borderRadius: 999,
      blurSigma: 0,
      enableBlur: false,
      fillColor: theme.glassFillElevated,
      padding: const EdgeInsets.all(3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _buildSegment('画册', AlbumLayoutMode.editorial, compact: compact),
          _buildSegment('网格', AlbumLayoutMode.grid, compact: compact),
        ],
      ),
    );
    final Widget bar = MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Container(
        height: topPadding + 54,
        padding: EdgeInsets.fromLTRB(
          compact ? 12 : 18,
          topPadding,
          compact ? 12 : 18,
          0,
        ),
        decoration: BoxDecoration(
          color: pinned
              ? theme.surfacePrimary.withValues(alpha: 0.94)
              : Colors.transparent,
          border: Border(
            bottom: BorderSide(
              color: theme.dividerColor.withValues(alpha: pinned ? 0.65 : 0.22),
              width: 0.5,
            ),
          ),
        ),
        child: Row(
          children: <Widget>[
            if (pinned)
              SpringPressable(
                onTap: onBack,
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Padding(
                  padding: EdgeInsets.only(
                    right: compact ? 6 : 10,
                    top: 6,
                    bottom: 6,
                  ),
                  child: Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 17,
                    color: theme.textPrimary,
                  ),
                ),
              ),
            if (hasMotion)
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    return SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: constraints.maxWidth,
                        ),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                layoutToggle,
                                SizedBox(width: compact ? 5 : 8),
                                LiquidGlassContainer(
                                  key: const Key('album_motion_filter_toggle'),
                                  theme: theme,
                                  borderRadius: 999,
                                  blurSigma: 0,
                                  enableBlur: false,
                                  fillColor: theme.glassFillElevated,
                                  padding: const EdgeInsets.all(3),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      _buildMotionSegment(
                                        key: const Key('album_filter_all'),
                                        label: '全部',
                                        active: !onlyMotionFilter,
                                        compact: compact,
                                        onTap: () => onOnlyMotionChanged(false),
                                      ),
                                      _buildMotionSegment(
                                        key: const Key('album_filter_motion'),
                                        label: '动态 ($motionCount)',
                                        active: onlyMotionFilter,
                                        showIcon: true,
                                        compact: compact,
                                        onTap: () => onOnlyMotionChanged(true),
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
                  },
                ),
              )
            else ...<Widget>[
              layoutToggle,
              const Spacer(),
            ],
            if (hasMotion) SizedBox(width: compact ? 6 : 8),
            if (isPinned)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  SpringPressable(
                    onTap: onToggleSelecting,
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: LiquidGlassContainer(
                      theme: theme,
                      borderRadius: 999,
                      blurSigma: 0,
                      enableBlur: false,
                      fillColor: isSelecting
                          ? theme.accent.withValues(alpha: 0.25)
                          : theme.glassFillElevated,
                      padding: EdgeInsets.symmetric(
                        horizontal: compact ? 8.5 : 10.5,
                        vertical: 5.5,
                      ),
                      child: Text(
                        isSelecting ? '完成' : '管理',
                        style: TextStyle(
                          fontSize: compact ? 11.5 : 12,
                          color: isSelecting ? theme.accent : theme.textPrimary,
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: compact ? 4 : 6),
                  SpringPressable(
                    onTap: onMoreTap,
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: LiquidGlassContainer(
                      theme: theme,
                      borderRadius: 999,
                      blurSigma: 0,
                      enableBlur: false,
                      fillColor: theme.glassFillElevated,
                      padding: EdgeInsets.all(compact ? 6 : 7),
                      child: Icon(
                        Icons.more_horiz_rounded,
                        size: 16,
                        color: theme.textPrimary,
                      ),
                    ),
                  ),
                ],
              )
            else
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth:
                      hasMotion ? (compact ? 66 : 104) : (compact ? 116 : 160),
                ),
                child: ValueListenableBuilder<int>(
                  valueListenable: interactionStore.totalExtraHeartsNotifier,
                  builder: (context, _, _) {
                    final hearts = interactionStore.totalHearts(album);
                    final text = onlyMotionFilter
                        ? '$motionCount 帧动态'
                        : (compact && hasMotion
                            ? '${album.photos.length} 帧'
                            : '${album.photos.length} 帧 · $hearts 心动');
                    return Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.secondaryMetaStyle.copyWith(
                        fontSize: compact ? 11 : 12,
                        color: theme.textSecondary,
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
    if (!pinned) return bar;
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: bar,
      ),
    );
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
          horizontal: compact ? 9.5 : 13,
          vertical: 5,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: active ? theme.controlActiveBg : Colors.transparent,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: compact ? 11.5 : 12.5,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: active ? theme.controlActiveFg : theme.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildMotionSegment({
    required Key key,
    required String label,
    required bool active,
    required VoidCallback onTap,
    required bool compact,
    bool showIcon = false,
  }) {
    return GestureDetector(
      key: key,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 7.5 : 10,
          vertical: 5,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: active ? theme.controlActiveBg : Colors.transparent,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (showIcon) ...<Widget>[
              Icon(
                Icons.motion_photos_on_rounded,
                size: compact ? 11 : 12,
                color: active ? theme.controlActiveFg : theme.accent,
              ),
              SizedBox(width: compact ? 2 : 3),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: compact ? 11.2 : 12,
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
        oldDelegate.layoutMode != layoutMode ||
        oldDelegate.motionCount != motionCount ||
        oldDelegate.onlyMotionFilter != onlyMotionFilter ||
        oldDelegate.theme.accent != theme.accent ||
        oldDelegate.theme.isLight != theme.isLight;
  }
}
