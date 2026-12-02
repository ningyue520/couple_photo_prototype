import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/tilt_sensor_service.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';
import '../widgets/album_action_sheets.dart';
import '../widgets/create_album_sheet.dart';
import '../widgets/gallery_photo_card.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/photo_zoom_route.dart';
import '../widgets/silk_shader_canvas.dart';
import '../widgets/spring_pressable.dart';
import 'album_page.dart';
import 'memory_player_page.dart';
import 'photo_viewer_page.dart';

enum _HomeTab { albums, timeline }

/// 顶层双态主壳首页：
/// - 「相册分类馆」：大留白刊头 + 动态分类胶囊 + 置顶全宽大画报卡 + 双列错落胶片封面卡
/// - 「全部照片时间流」：按日期分组 + 2/3/4 列网格密度切换 + 批量选图归类/删除
/// - 全页面与底层画册背景、Liquid Glass 容器、状态栏图标均随当前曝光照片真·实时自适应明暗配色
class HomeShellPage extends StatefulWidget {
  const HomeShellPage({
    super.key,
    required this.libraryStore,
    required this.interactionStore,
  });

  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;

  @override
  State<HomeShellPage> createState() => _HomeShellPageState();
}

class _HomeShellPageState extends State<HomeShellPage> {
  final ScrollController _albumsScrollCtrl = ScrollController();
  final ScrollController _timelineScrollCtrl = ScrollController();
  final ValueNotifier<String?> _hiddenSourcePhotoId = ValueNotifier<String?>(null);
  final Map<String, GlobalKey> _timelineKeys = <String, GlobalKey>{};

  _HomeTab _activeTab = _HomeTab.albums;
  String _selectedCategory = '全部';
  int _gridColumns = 3;

  bool _isTimelineSelecting = false;
  final Set<String> _selectedCompositeKeys = <String>{};

  bool _dockDimmed = false;
  double _lastScrollPixels = 0.0;
  Timer? _dockRestoreTimer;

  @override
  void initState() {
    super.initState();
    TiltSensorService.instance.attach();
    _albumsScrollCtrl.addListener(_onScrollChanged);
    _timelineScrollCtrl.addListener(_onScrollChanged);
  }

  @override
  void dispose() {
    _dockRestoreTimer?.cancel();
    TiltSensorService.instance.detach();
    _albumsScrollCtrl
      ..removeListener(_onScrollChanged)
      ..dispose();
    _timelineScrollCtrl
      ..removeListener(_onScrollChanged)
      ..dispose();
    _hiddenSourcePhotoId.dispose();
    super.dispose();
  }

  void _onScrollChanged() {
    final ctrl = _activeTab == _HomeTab.albums
        ? _albumsScrollCtrl
        : _timelineScrollCtrl;
    if (!ctrl.hasClients) return;
    final pixels = ctrl.position.pixels;
    final delta = pixels - _lastScrollPixels;
    _lastScrollPixels = pixels;

    if (delta > 6 && pixels > 40) {
      if (!_dockDimmed && mounted) {
        setState(() => _dockDimmed = true);
      }
      _scheduleDockRestore();
    } else if (delta < -6) {
      if (_dockDimmed && mounted) {
        setState(() => _dockDimmed = false);
      }
      _dockRestoreTimer?.cancel();
    } else if (_dockDimmed) {
      _scheduleDockRestore();
    }
  }

  void _scheduleDockRestore() {
    _dockRestoreTimer?.cancel();
    _dockRestoreTimer = Timer(const Duration(milliseconds: 280), () {
      if (mounted && _dockDimmed) {
        setState(() => _dockDimmed = false);
      }
    });
  }

  String _compositeKey(LibraryPhotoEntry entry) =>
      '${entry.album.albumId}::${entry.photo.id}';

  GlobalKey _keyForTimelinePhoto(String photoId) {
    return _timelineKeys.putIfAbsent(photoId, GlobalKey.new);
  }

  Rect? _resolveTimelineRect(String photoId) {
    final key = _timelineKeys[photoId];
    final ctx = key?.currentContext;
    if (ctx == null) return null;
    final renderObj = ctx.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize) return null;
    final topLeft = renderObj.localToGlobal(Offset.zero);
    return topLeft & renderObj.size;
  }

  AdaptivePhotoTheme _resolveCurrentTheme() {
    if (_activeTab == _HomeTab.albums) {
      final list = widget.libraryStore.albumsForCategory(_selectedCategory);
      if (list.isNotEmpty) {
        return AdaptivePhotoTheme.fromAlbum(list.first);
      }
      final all = widget.libraryStore.albums;
      if (all.isNotEmpty) {
        return AdaptivePhotoTheme.fromAlbum(all.first);
      }
      return AdaptivePhotoTheme.fallbackDark;
    } else {
      final allEntries = widget.libraryStore.allPhotoEntries();
      if (allEntries.isNotEmpty) {
        return AdaptivePhotoTheme.fromPhoto(allEntries.first.photo);
      }
      return AdaptivePhotoTheme.fallbackDark;
    }
  }

  Future<void> _openAlbum(AlbumModel album) async {
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => AlbumPage(
          albumId: album.albumId,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
        ),
      ),
    );
  }

  Future<void> _playAlbumMemory(AlbumModel album) async {
    if (album.photos.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('这本相册里还没有照片，先添几张进来吧')),
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => MemoryPlayerPage(
          album: album,
          store: widget.interactionStore,
        ),
      ),
    );
  }

  Future<void> _handleCreateAlbum(AdaptivePhotoTheme theme) async {
    final created = await showCreateOrEditAlbumSheet(
      context,
      libraryStore: widget.libraryStore,
      theme: theme,
    );
    if (created != null && mounted) {
      setState(() {
        _activeTab = _HomeTab.albums;
        if (_selectedCategory != '全部' &&
            _selectedCategory != created.category) {
          _selectedCategory = created.category;
        }
      });
    }
  }

  Future<void> _handleQuickImportFromTimeline(AdaptivePhotoTheme theme) async {
    final records = await showImportPhotosSheet(context, theme: theme);
    if (records.isEmpty || !mounted) return;
    final targetAlbumId = await showMovePhotosSheet(
      context,
      libraryStore: widget.libraryStore,
      theme: theme,
    );
    if (targetAlbumId == null || !mounted) return;
    final store = widget.libraryStore;
    await store.addPhotosToAlbum(targetAlbumId, records);
    if (mounted && await saveImportedPhotos(context, store, records)) {
      V3HapticsBridge.trigger('heart_bloom');
    }
  }

  Future<void> _handleDockPlusPressed(AdaptivePhotoTheme theme) async {
    if (_activeTab == _HomeTab.timeline) {
      await _handleQuickImportFromTimeline(theme);
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: LiquidGlassContainer(
              theme: theme,
              fillColor: theme.glassFillElevated,
              borderRadius: 24,
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  ListTile(
                    leading: Icon(Icons.add_photo_alternate_outlined,
                        color: theme.accent),
                    title: Text(
                      '新建一本相册',
                      style: AppTheme.bodyStyle.copyWith(
                        color: theme.textPrimary,
                      ),
                    ),
                    subtitle: Text(
                      '可命名、选分类并立刻导入照片',
                      style: AppTheme.secondaryMetaStyle.copyWith(
                        fontSize: 12,
                        color: theme.textSecondary,
                      ),
                    ),
                    onTap: () => Navigator.of(sheetCtx).pop('new_album'),
                  ),
                  Divider(height: 1, color: theme.dividerColor),
                  ListTile(
                    leading: Icon(Icons.photo_library_outlined,
                        color: theme.accent),
                    title: Text(
                      '导入照片并归类',
                      style: AppTheme.bodyStyle.copyWith(
                        color: theme.textPrimary,
                      ),
                    ),
                    onTap: () => Navigator.of(sheetCtx).pop('import_photos'),
                  ),
                  Divider(height: 1, color: theme.dividerColor),
                  ListTile(
                    leading: Icon(Icons.sell_outlined, color: theme.accent),
                    title: Text(
                      '新建相册分类',
                      style: AppTheme.bodyStyle.copyWith(
                        color: theme.textPrimary,
                      ),
                    ),
                    onTap: () => Navigator.of(sheetCtx).pop('new_category'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );

    if (!mounted) return;
    if (action == 'new_album') {
      await _handleCreateAlbum(theme);
    } else if (action == 'import_photos') {
      await _handleQuickImportFromTimeline(theme);
    } else if (action == 'new_category') {
      final name = await showCategoryNameDialog(context, theme: theme);
      if (name != null) {
        widget.libraryStore.addCategory(name);
      }
    }
  }

  Future<void> _showCategoryContextMenu(
    String category,
    AdaptivePhotoTheme theme,
  ) async {
    V3HapticsBridge.trigger('light_tap');
    final canDelete = widget.libraryStore.categories.length > 1;
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: LiquidGlassContainer(
              theme: theme,
              fillColor: theme.glassFillElevated,
              borderRadius: 24,
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Text(
                      '管理分类 · $category',
                      style: AppTheme.chapterQuoteStyle.copyWith(
                        fontSize: 15,
                        color: theme.textPrimary,
                      ),
                    ),
                  ),
                  Divider(height: 1, color: theme.dividerColor),
                  ListTile(
                    leading: Icon(Icons.edit_outlined, color: theme.accent),
                    title: Text(
                      '重命名分类',
                      style: TextStyle(color: theme.textPrimary),
                    ),
                    onTap: () => Navigator.of(sheetCtx).pop('rename'),
                  ),
                  if (canDelete) ...<Widget>[
                    Divider(height: 1, color: theme.dividerColor),
                    ListTile(
                      leading: const Icon(
                        Icons.delete_outline_rounded,
                        color: Color(0xFFFF6B7A),
                      ),
                      title: const Text(
                        '删除此分类',
                        style: TextStyle(color: Color(0xFFFF6B7A)),
                      ),
                      subtitle: Text(
                        '该分类下的相册将自动保留并归入首个可用分类',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: theme.textSecondary,
                        ),
                      ),
                      onTap: () => Navigator.of(sheetCtx).pop('delete'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );

    if (!mounted) return;
    if (action == 'rename') {
      final renamed = await showCategoryNameDialog(
        context,
        theme: theme,
        title: '重命名分类',
        initialValue: category,
      );
      if (renamed != null && widget.libraryStore.renameCategory(category, renamed)) {
        if (_selectedCategory == category) {
          setState(() => _selectedCategory = renamed);
        }
      }
    } else if (action == 'delete') {
      widget.libraryStore.deleteCategory(category);
      if (_selectedCategory == category) {
        setState(() => _selectedCategory = '全部');
      }
    }
  }

  Future<void> _showAlbumContextMenu(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    V3HapticsBridge.trigger('light_tap');
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: LiquidGlassContainer(
              theme: theme,
              fillColor: theme.glassFillElevated,
              borderRadius: 24,
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Text(
                      album.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.chapterQuoteStyle.copyWith(
                        fontSize: 15.5,
                        color: theme.textPrimary,
                      ),
                    ),
                  ),
                  Divider(height: 1, color: theme.dividerColor),
                  ListTile(
                    leading: Icon(
                      album.isPinned
                          ? Icons.push_pin_rounded
                          : Icons.push_pin_outlined,
                      color: theme.accent,
                    ),
                    title: Text(
                      album.isPinned ? '取消置顶' : '置顶到大画报位置',
                      style: TextStyle(color: theme.textPrimary),
                    ),
                    onTap: () => Navigator.of(sheetCtx).pop('pin'),
                  ),
                  Divider(height: 1, color: theme.dividerColor),
                  ListTile(
                    leading: Icon(Icons.edit_outlined, color: theme.accent),
                    title: Text(
                      '编辑相册与分类',
                      style: TextStyle(color: theme.textPrimary),
                    ),
                    onTap: () => Navigator.of(sheetCtx).pop('edit'),
                  ),
                  Divider(height: 1, color: theme.dividerColor),
                  ListTile(
                    leading: Icon(Icons.add_photo_alternate_outlined,
                        color: theme.accent),
                    title: Text(
                      '添置新照片到本册',
                      style: TextStyle(color: theme.textPrimary),
                    ),
                    onTap: () => Navigator.of(sheetCtx).pop('add_photos'),
                  ),
                  Divider(height: 1, color: theme.dividerColor),
                  ListTile(
                    leading: const Icon(
                      Icons.delete_outline_rounded,
                      color: Color(0xFFFF6B7A),
                    ),
                    title: const Text(
                      '删除此相册',
                      style: TextStyle(color: Color(0xFFFF6B7A)),
                    ),
                    onTap: () => Navigator.of(sheetCtx).pop('delete'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );

    if (!mounted) return;
    if (action == 'pin') {
      widget.libraryStore.updateAlbum(
        albumId: album.albumId,
        isPinned: !album.isPinned,
      );
    } else if (action == 'edit') {
      await showCreateOrEditAlbumSheet(
        context,
        libraryStore: widget.libraryStore,
        theme: theme,
        existingAlbum: album,
      );
    } else if (action == 'add_photos') {
      final records = await showImportPhotosSheet(context, theme: theme);
      if (records.isNotEmpty && mounted) {
        final store = widget.libraryStore;
        await store.addPhotosToAlbum(album.albumId, records);
        if (mounted) await saveImportedPhotos(context, store, records);
      }
    } else if (action == 'delete') {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (dCtx) => AlertDialog(
          backgroundColor: theme.surfaceSecondary,
          title: Text('删除「${album.title}」？',
              style: TextStyle(color: theme.textPrimary, fontSize: 17)),
          content: Text(
            '该相册及其内的 ${album.photos.length} 张照片记录将从本地移除。',
            style: TextStyle(color: theme.textSecondary, fontSize: 13.5),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dCtx).pop(false),
              child: Text('再想想', style: TextStyle(color: theme.textSecondary)),
            ),
            TextButton(
              onPressed: () => Navigator.of(dCtx).pop(true),
              child: const Text('确认删除',
                  style: TextStyle(color: Color(0xFFFF6B7A))),
            ),
          ],
        ),
      );
      if (confirm == true && mounted) {
        await performAlbumDeletion(
          context,
          widget.libraryStore,
          () => widget.libraryStore.deleteAlbum(album.albumId),
        );
      }
    }
  }

  Future<void> _openTimelineViewer(
    List<LibraryPhotoEntry> allEntries,
    int index,
  ) async {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final tier = _gridColumns <= 2
        ? PhotoDecodeTier.editorialCard
        : PhotoDecodeTier.microGrid;

    final thumbProviders = <String, ImageProvider>{};
    for (final entry in allEntries) {
      thumbProviders[entry.photo.id] = PhotoImageProviders.forTier(
        entry.photo.assetPath,
        tier: tier,
        logicalScreenWidth: screenWidth / _gridColumns,
        devicePixelRatio: dpr,
      );
    }

    final initial = allEntries[index].photo;
    final handle = PhotoZoomHandle(
      initialPhoto: initial,
      initialProvider: thumbProviders[initial.id]!,
      sourceRadius: 10.0,
    );

    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      PhotoZoomRoute(
        handle: handle,
        resolveSourceRect: _resolveTimelineRect,
        hiddenPhotoIdNotifier: _hiddenSourcePhotoId,
        pageBuilder: (routeCtx, routeAnimation, hideViewerPhotoNotifier) {
          return PhotoViewerPage(
            entries: allEntries,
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
                theme: AdaptivePhotoTheme.fromPhoto(entry.photo),
              );
            },
            onRequestMovePhoto: (ctx, entry) async {
              final targetId = await showMovePhotosSheet(
                ctx,
                libraryStore: widget.libraryStore,
                theme: AdaptivePhotoTheme.fromPhoto(entry.photo),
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

  Future<void> _moveSelectedTimelinePhotos(
    List<LibraryPhotoEntry> allEntries,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedCompositeKeys.isEmpty) return;
    final targetAlbumId = await showMovePhotosSheet(
      context,
      libraryStore: widget.libraryStore,
      theme: theme,
    );
    if (targetAlbumId == null || !mounted) return;

    final groupedByFrom = <String, List<String>>{};
    for (final entry in allEntries) {
      if (_selectedCompositeKeys.contains(_compositeKey(entry)) &&
          entry.album.albumId != targetAlbumId) {
        groupedByFrom
            .putIfAbsent(entry.album.albumId, () => <String>[])
            .add(entry.photo.id);
      }
    }
    for (final kv in groupedByFrom.entries) {
      widget.libraryStore.movePhotos(
        fromAlbumId: kv.key,
        toAlbumId: targetAlbumId,
        photoIds: kv.value,
      );
    }
    setState(() {
      _selectedCompositeKeys.clear();
      _isTimelineSelecting = false;
    });
    V3HapticsBridge.trigger('heart_bloom');
  }

  Future<void> _deleteSelectedTimelinePhotos(
    List<LibraryPhotoEntry> allEntries,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedCompositeKeys.isEmpty) return;
    final count = _selectedCompositeKeys.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        backgroundColor: theme.surfaceSecondary,
        title: Text('删除选中的 $count 张照片？',
            style: TextStyle(color: theme.textPrimary, fontSize: 17)),
        content: Text(
          '删除后照片将从对应相册移除，无法撤销。',
          style: TextStyle(color: theme.textSecondary, fontSize: 13.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dCtx).pop(false),
            child: Text('取消', style: TextStyle(color: theme.textSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dCtx).pop(true),
            child: const Text('删除', style: TextStyle(color: Color(0xFFFF6B7A))),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final groupedByFrom = <String, List<String>>{};
    for (final entry in allEntries) {
      if (_selectedCompositeKeys.contains(_compositeKey(entry))) {
        groupedByFrom
            .putIfAbsent(entry.album.albumId, () => <String>[])
            .add(entry.photo.id);
      }
    }
    for (final kv in groupedByFrom.entries) {
      if (!mounted) return;
      final removed = await performAlbumDeletion(
        context,
        widget.libraryStore,
        () => widget.libraryStore.deletePhotos(
          albumId: kv.key,
          photoIds: kv.value,
        ),
      );
      if (!removed) return;
    }
    if (mounted) {
      setState(() {
        _selectedCompositeKeys.clear();
        _isTimelineSelecting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[
        widget.libraryStore,
        TiltSensorService.instance.tilt,
      ]),
      builder: (context, _) {
        final store = widget.libraryStore;
        if (_selectedCategory != '全部' &&
            !store.categories.contains(_selectedCategory)) {
          _selectedCategory = '全部';
        }
        final theme = _resolveCurrentTheme();
        final tilt = TiltSensorService.instance.tilt.value;
        final safeBottom = MediaQuery.paddingOf(context).bottom;

        final allEntries = store.allPhotoEntries();

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: theme.statusBarIconBrightness,
            statusBarBrightness:
                theme.isLight ? Brightness.light : Brightness.dark,
            systemNavigationBarColor: theme.surfacePrimary,
            systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
          ),
          child: Scaffold(
          backgroundColor: theme.surfacePrimary,
          body: SilkShaderCanvas(
            theme: theme,
            tilt: tilt,
            tyndallIntensity: 0.72,
            child: Stack(
              children: <Widget>[
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 280),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  child: _activeTab == _HomeTab.albums
                      ? _buildAlbumsView(context, theme, tilt, safeBottom)
                      : _buildTimelineView(
                          context,
                          theme,
                          allEntries,
                          safeBottom,
                        ),
                ),
                // 底部悬浮栏（浏览态极简双态 Dock 或 批量管理操作栏）
                Positioned(
                  left: 18,
                  right: 18,
                  bottom: safeBottom + 14,
                  child: _isTimelineSelecting && _activeTab == _HomeTab.timeline
                      ? _buildTimelineSelectionBar(theme, allEntries)
                      : _buildFloatingDock(theme, tilt),
                ),
              ],
            ),
          ),
        ),
        );
      },
    );
  }

  Widget _buildAlbumsView(
    BuildContext context,
    AdaptivePhotoTheme theme,
    Offset tilt,
    double safeBottom,
  ) {
    final store = widget.libraryStore;
    final filteredAlbums = store.albumsForCategory(_selectedCategory);
    final totalPhotoCount = store.allPhotoEntries().length;
    final featured = filteredAlbums.isNotEmpty ? filteredAlbums.first : null;
    final secondaryAlbums =
        filteredAlbums.length > 1 ? filteredAlbums.sublist(1) : const <AlbumModel>[];
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);

    return CustomScrollView(
      key: const ValueKey<String>('home_albums_tab'),
      controller: _albumsScrollCtrl,
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      slivers: <Widget>[
        // 大留白高定刊头
        SliverToBoxAdapter(
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          '与你同框',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.albumTitleStyle.copyWith(
                            fontSize: 30,
                            letterSpacing: 1.4,
                            color: theme.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      SpringPressable(
                        onTap: () => _handleCreateAlbum(theme),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: LiquidGlassContainer(
                          theme: theme,
                          borderRadius: 999,
                          blurSigma: 16,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(Icons.add_rounded,
                                  size: 16, color: theme.accent),
                              const SizedBox(width: 4),
                              Text(
                                '新建相册',
                                style: AppTheme.secondaryMetaStyle.copyWith(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: theme.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: <Widget>[
                      SpringPressable(
                        onTap: () => showCoupleLabelDialog(
                          context,
                          libraryStore: store,
                          theme: theme,
                        ),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: LiquidGlassContainer(
                          theme: theme,
                          borderRadius: 999,
                          blurSigma: 12,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 5,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.favorite_rounded,
                                size: 12,
                                color: theme.accent,
                              ),
                              const SizedBox(width: 5),
                              ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 165),
                                child: Text(
                                  store.coupleLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.secondaryMetaStyle.copyWith(
                                    fontSize: 12,
                                    color: theme.textPrimary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.edit_outlined,
                                size: 11,
                                color: theme.textSecondary,
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '${store.albums.length} 本影集 · $totalPhotoCount 帧心动',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: AppTheme.secondaryMetaStyle.copyWith(
                            fontSize: 12,
                            color: theme.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),

        // 动态分类横向胶囊栏
        SliverToBoxAdapter(
          child: SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 3),
              children: <Widget>[
                _buildCategoryPill('全部', theme, editable: false),
                ...store.categories.map(
                  (c) => _buildCategoryPill(c, theme, editable: true),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 2),
                  child: SpringPressable(
                    onTap: () async {
                      final name = await showCategoryNameDialog(
                        context,
                        theme: theme,
                      );
                      if (name != null && store.addCategory(name)) {
                        setState(() => _selectedCategory = name);
                      }
                    },
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: theme.dividerColor,
                          width: 0.9,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(Icons.add_rounded,
                              size: 14, color: theme.textSecondary),
                          const SizedBox(width: 2),
                          Text(
                            '分类',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: theme.textSecondary,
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

        const SliverToBoxAdapter(child: SizedBox(height: 14)),

        if (filteredAlbums.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 40),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(
                    Icons.photo_album_outlined,
                    size: 46,
                    color: theme.textSecondary.withValues(alpha: 0.65),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '「$_selectedCategory」里还没有相册',
                    style: AppTheme.chapterQuoteStyle.copyWith(
                      color: theme.textPrimary,
                      fontSize: 16.5,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '点击新建一本专属相册，把合照和旅行回忆按主题收进画廊',
                    textAlign: TextAlign.center,
                    style: AppTheme.secondaryMetaStyle.copyWith(
                      color: theme.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 20),
                  SpringPressable(
                    onTap: () => _handleCreateAlbum(theme),
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 11,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.accent,
                      ),
                      child: Text(
                        '创建「$_selectedCategory」相册',
                        style: TextStyle(
                          color: theme.onAccent,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )
        else ...<Widget>[
          // 首张置顶/最新全宽大画报卡
          if (featured != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
                child: _buildFeaturedAlbumCard(
                  featured,
                  screenWidth: screenWidth,
                  dpr: dpr,
                  tilt: tilt,
                  highlightNew:
                      store.recentlyAddedAlbumId == featured.albumId,
                ),
              ),
            ),

          // 双列错落胶片封面卡
          if (secondaryAlbums.isNotEmpty)
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              sliver: SliverGrid(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final album = secondaryAlbums[index];
                    return _buildSecondaryAlbumCard(
                      album,
                      pageTheme: theme,
                      screenWidth: screenWidth,
                      dpr: dpr,
                      highlightNew:
                          store.recentlyAddedAlbumId == album.albumId,
                    );
                  },
                  childCount: secondaryAlbums.length,
                ),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  crossAxisSpacing: 14,
                  mainAxisSpacing: 16,
                  childAspectRatio: 0.67,
                ),
              ),
            ),
        ],

        SliverToBoxAdapter(child: SizedBox(height: safeBottom + 104)),
      ],
    );
  }

  Widget _buildCategoryPill(
    String category,
    AdaptivePhotoTheme theme, {
    required bool editable,
  }) {
    final selected = _selectedCategory == category;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: GestureDetector(
        onLongPress: editable
            ? () => _showCategoryContextMenu(category, theme)
            : null,
        child: SpringPressable(
          onTap: () {
            if (!selected) {
              V3HapticsBridge.trigger('light_tap');
              setState(() => _selectedCategory = category);
            }
          },
          borderRadius: 999,
          rippleColor: theme.accent,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 7),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: selected ? theme.accent : theme.glassFill,
              border: Border.all(
                color: selected
                    ? theme.accent
                    : theme.innerHighlightColor.withValues(alpha: 0.4),
                width: 0.8,
              ),
              boxShadow: selected
                  ? <BoxShadow>[
                      BoxShadow(
                        color: theme.accent.withValues(alpha: 0.28),
                        blurRadius: 14,
                        offset: const Offset(0, 4),
                      ),
                    ]
                  : null,
            ),
            child: Text(
              category,
              style: AppTheme.secondaryMetaStyle.copyWith(
                fontSize: 13,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: selected ? theme.onAccent : theme.textPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFeaturedAlbumCard(
    AlbumModel album, {
    required double screenWidth,
    required double dpr,
    required Offset tilt,
    required bool highlightNew,
  }) {
    final albumTheme = AdaptivePhotoTheme.fromAlbum(album);
    final cover = album.coverPhotoOrNull;

    Widget card = GestureDetector(
      onLongPress: () => _showAlbumContextMenu(album, albumTheme),
      child: SpringPressable(
        onTap: () => _openAlbum(album),
        borderRadius: 22,
        pressedScale: 0.975,
        rippleColor: albumTheme.accent,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: albumTheme.photoAmbientGlowColor,
                blurRadius: 30,
                spreadRadius: -4,
                offset: const Offset(0, 14),
              ),
              BoxShadow(
                color: albumTheme.photoShadowColor,
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(22),
            child: AspectRatio(
              aspectRatio: 1.36,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  if (cover != null)
                    Image(
                      image: PhotoImageProviders.forTier(
                        cover.assetPath,
                        tier: PhotoDecodeTier.fullHero,
                        logicalScreenWidth: screenWidth,
                        devicePixelRatio: dpr,
                      ),
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                    )
                  else
                    Container(
                      color: albumTheme.surfaceSecondary,
                      child: Center(
                        child: Icon(
                          Icons.photo_library_outlined,
                          size: 46,
                          color: albumTheme.textSecondary,
                        ),
                      ),
                    ),
                  // 底部氛围渐变护眼层
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[
                            Colors.transparent,
                            Colors.black.withValues(alpha: 0.08),
                            Colors.black.withValues(alpha: 0.62),
                          ],
                          stops: const <double>[0.45, 0.72, 1.0],
                        ),
                      ),
                    ),
                  ),
                  // 内高光折射描边
                  Positioned.fill(
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(
                            color: albumTheme.innerHighlightColor,
                            width: 0.6,
                          ),
                        ),
                      ),
                    ),
                  ),
                  // 左上置顶 / 分类角标
                  Positioned(
                    top: 14,
                    left: 14,
                    child: LiquidGlassContainer(
                      theme: albumTheme,
                      borderRadius: 999,
                      blurSigma: 14,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (album.isPinned) ...<Widget>[
                            Icon(Icons.push_pin_rounded,
                                size: 11, color: albumTheme.accent),
                            const SizedBox(width: 4),
                          ],
                          Text(
                            album.category,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: albumTheme.textPrimary,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // 底部文字区 + 快捷回忆放映宝石钮
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: 14,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Text(
                                album.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.albumTitleStyle.copyWith(
                                  fontSize: 22,
                                  color: Colors.white,
                                  shadows: <Shadow>[
                                    Shadow(
                                      color: Colors.black.withValues(alpha: 0.4),
                                      blurRadius: 10,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${album.date} · ${album.photos.length} 帧记忆',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.secondaryMetaStyle.copyWith(
                                  fontSize: 12,
                                  color: Colors.white.withValues(alpha: 0.85),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        JewelPlayButton(
                          size: 46,
                          tilt: tilt,
                          theme: albumTheme,
                          accentColor: albumTheme.accent,
                          semanticLabel: '放映回忆',
                          onPressed: () => _playAlbumMemory(album),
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
    );

    if (highlightNew) {
      card = TweenAnimationBuilder<double>(
        key: ValueKey<String>('new_album_${album.albumId}'),
        tween: Tween<double>(begin: 0.92, end: 1.0),
        duration: const Duration(milliseconds: 340),
        curve: Curves.easeOutBack,
        builder: (context, scale, child) => Transform.scale(
          scale: scale,
          child: ShimmerSweep(
            borderRadius: 22,
            tintColor: albumTheme.accent,
            child: child!,
          ),
        ),
        child: card,
      );
    }
    return card;
  }

  Widget _buildSecondaryAlbumCard(
    AlbumModel album, {
    required AdaptivePhotoTheme pageTheme,
    required double screenWidth,
    required double dpr,
    required bool highlightNew,
  }) {
    final albumTheme = AdaptivePhotoTheme.fromAlbum(album);
    final cover = album.coverPhotoOrNull;

    Widget card = GestureDetector(
      onLongPress: () => _showAlbumContextMenu(album, albumTheme),
      child: SpringPressable(
        onTap: () => _openAlbum(album),
        borderRadius: 16,
        pressedScale: 0.965,
        rippleColor: albumTheme.accent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: albumTheme.photoAmbientGlowColor,
                      blurRadius: 20,
                      spreadRadius: -4,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      if (cover != null)
                        Image(
                          image: PhotoImageProviders.forTier(
                            cover.assetPath,
                            tier: PhotoDecodeTier.editorialCard,
                            logicalScreenWidth: screenWidth * 0.48,
                            devicePixelRatio: dpr,
                          ),
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                        )
                      else
                        Container(
                          color: albumTheme.surfaceSecondary,
                          child: Center(
                            child: Icon(
                              Icons.photo_album_outlined,
                              size: 32,
                              color: albumTheme.textSecondary,
                            ),
                          ),
                        ),
                      Positioned.fill(
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: albumTheme.innerHighlightColor,
                                width: 0.6,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 8,
                        left: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: Colors.black.withValues(alpha: 0.42),
                          ),
                          child: Text(
                            album.category,
                            style: const TextStyle(
                              fontSize: 10.5,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              album.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.chapterQuoteStyle.copyWith(
                fontSize: 14.5,
                color: pageTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              '${album.date} · ${album.photos.length}张',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.secondaryMetaStyle.copyWith(
                fontSize: 11.5,
                color: pageTheme.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );

    if (highlightNew) {
      card = TweenAnimationBuilder<double>(
        key: ValueKey<String>('new_card_${album.albumId}'),
        tween: Tween<double>(begin: 0.9, end: 1.0),
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutBack,
        builder: (context, scale, child) => Transform.scale(
          scale: scale,
          child: child,
        ),
        child: card,
      );
    }
    return card;
  }

  Widget _buildTimelineView(
    BuildContext context,
    AdaptivePhotoTheme theme,
    List<LibraryPhotoEntry> allEntries,
    double safeBottom,
  ) {
    final groups = widget.libraryStore.groupedAllPhotosByDate();
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final decodeTier = _gridColumns <= 2
        ? PhotoDecodeTier.editorialCard
        : PhotoDecodeTier.microGrid;

    // 预建全库索引映射以秒级定位点击的索引
    final indexMap = <String, int>{};
    for (var i = 0; i < allEntries.length; i++) {
      indexMap[_compositeKey(allEntries[i])] = i;
    }

    return CustomScrollView(
      key: const ValueKey<String>('home_timeline_tab'),
      controller: _timelineScrollCtrl,
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      slivers: <Widget>[
        SliverToBoxAdapter(
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '全部时光',
                          style: AppTheme.albumTitleStyle.copyWith(
                            fontSize: 28,
                            color: theme.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '共 ${allEntries.length} 帧温柔瞬间',
                          style: AppTheme.secondaryMetaStyle.copyWith(
                            fontSize: 12,
                            color: theme.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  // 2列 / 3列 / 4列 密度切换胶囊
                  LiquidGlassContainer(
                    theme: theme,
                    borderRadius: 999,
                    blurSigma: 14,
                    padding: const EdgeInsets.all(3),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <int>[2, 3, 4].map((cols) {
                        final active = _gridColumns == cols;
                        return GestureDetector(
                          onTap: () {
                            if (_gridColumns != cols) {
                              V3HapticsBridge.trigger('light_tap');
                              setState(() => _gridColumns = cols);
                            }
                          },
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOutCubic,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: active ? theme.accent : Colors.transparent,
                            ),
                            child: Text(
                              '$cols列',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: active
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: active
                                    ? theme.onAccent
                                    : theme.textSecondary,
                              ),
                            ),
                          ),
                        );
                      }).toList(growable: false),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SpringPressable(
                    onTap: () {
                      V3HapticsBridge.trigger('light_tap');
                      setState(() {
                        _isTimelineSelecting = !_isTimelineSelecting;
                        if (!_isTimelineSelecting) {
                          _selectedCompositeKeys.clear();
                        }
                      });
                    },
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: LiquidGlassContainer(
                      theme: theme,
                      borderRadius: 999,
                      blurSigma: 14,
                      fillColor: _isTimelineSelecting
                          ? theme.accent.withValues(alpha: 0.25)
                          : null,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      child: Text(
                        _isTimelineSelecting ? '完成' : '选择',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: _isTimelineSelecting
                              ? theme.accent
                              : theme.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        if (groups.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(
                    Icons.photo_outlined,
                    size: 44,
                    color: theme.textSecondary.withValues(alpha: 0.6),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '还没有收入照片',
                    style: AppTheme.chapterQuoteStyle.copyWith(
                      color: theme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  SpringPressable(
                    onTap: () => _handleQuickImportFromTimeline(theme),
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.accent,
                      ),
                      child: Text(
                        '导入第一张照片',
                        style: TextStyle(color: theme.onAccent, fontSize: 13.5),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )
        else
          for (final group in groups) ...<Widget>[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                child: Row(
                  children: <Widget>[
                    Text(
                      group.dateLabel,
                      style: AppTheme.chapterQuoteStyle.copyWith(
                        fontSize: 15,
                        color: theme.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${group.entries.length}张',
                      style: AppTheme.secondaryMetaStyle.copyWith(
                        fontSize: 11.5,
                        color: theme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverGrid(
                delegate: SliverChildBuilderDelegate(
                  (context, idx) {
                    final entry = group.entries[idx];
                    final cKey = _compositeKey(entry);
                    final selected = _selectedCompositeKeys.contains(cKey);
                    final provider = PhotoImageProviders.forTier(
                      entry.photo.assetPath,
                      tier: decodeTier,
                      logicalScreenWidth: screenWidth / _gridColumns,
                      devicePixelRatio: dpr,
                    );
                    return GalleryPhotoCard(
                      photo: entry.photo,
                      provider: provider,
                      theme: theme,
                      sourceKey: _keyForTimelinePhoto(entry.photo.id),
                      hiddenPhotoIdListenable: _hiddenSourcePhotoId,
                      borderRadius: _gridColumns == 4 ? 8 : 11,
                      selectionMode: _isTimelineSelecting,
                      isSelected: selected,
                      onTap: () {
                        if (_isTimelineSelecting) {
                          V3HapticsBridge.trigger('light_tap');
                          setState(() {
                            if (selected) {
                              _selectedCompositeKeys.remove(cKey);
                            } else {
                              _selectedCompositeKeys.add(cKey);
                            }
                          });
                        } else {
                          final flatIdx = indexMap[cKey] ?? 0;
                          _openTimelineViewer(allEntries, flatIdx);
                        }
                      },
                      onLongPress: () {
                        V3HapticsBridge.trigger('light_tap');
                        setState(() {
                          _isTimelineSelecting = true;
                          _selectedCompositeKeys.add(cKey);
                        });
                      },
                    );
                  },
                  childCount: group.entries.length,
                ),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: _gridColumns,
                  crossAxisSpacing: _gridColumns == 4 ? 5 : 8,
                  mainAxisSpacing: _gridColumns == 4 ? 5 : 8,
                  childAspectRatio: 1.0,
                ),
              ),
            ),
          ],

        SliverToBoxAdapter(child: SizedBox(height: safeBottom + 104)),
      ],
    );
  }

  Widget _buildFloatingDock(AdaptivePhotoTheme theme, Offset tilt) {
    return Center(
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 220),
        opacity: _dockDimmed ? 0.34 : 1.0,
        child: AnimatedScale(
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          scale: _dockDimmed ? 0.93 : 1.0,
          child: LiquidGlassContainer(
            theme: theme,
            tilt: tilt,
            borderRadius: 999,
            blurSigma: 22,
            fillColor: theme.glassFillElevated,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _buildDockTabButton(
                  tab: _HomeTab.albums,
                  icon: Icons.photo_album_outlined,
                  activeIcon: Icons.photo_album_rounded,
                  label: '相册',
                  theme: theme,
                ),
                const SizedBox(width: 4),
                _buildDockTabButton(
                  tab: _HomeTab.timeline,
                  icon: Icons.grid_view_outlined,
                  activeIcon: Icons.grid_view_rounded,
                  label: '照片',
                  theme: theme,
                ),
                Container(
                  width: 1,
                  height: 20,
                  margin: const EdgeInsets.symmetric(horizontal: 6),
                  color: theme.dividerColor,
                ),
                SpringPressable(
                  onTap: () => _handleDockPlusPressed(theme),
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: theme.accent.withValues(alpha: 0.18),
                    ),
                    child: Icon(
                      Icons.add_rounded,
                      size: 20,
                      color: theme.accent,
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

  Widget _buildDockTabButton({
    required _HomeTab tab,
    required IconData icon,
    required IconData activeIcon,
    required String label,
    required AdaptivePhotoTheme theme,
  }) {
    final active = _activeTab == tab;
    return SpringPressable(
      onTap: () {
        if (!active) {
          V3HapticsBridge.trigger('light_tap');
          setState(() {
            _activeTab = tab;
            _dockDimmed = false;
            if (tab != _HomeTab.timeline) {
              _isTimelineSelecting = false;
              _selectedCompositeKeys.clear();
            }
          });
        }
      },
      borderRadius: 999,
      rippleColor: theme.accent,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: active ? theme.accent : Colors.transparent,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              active ? activeIcon : icon,
              size: 17,
              color: active ? theme.onAccent : theme.textSecondary,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: AppTheme.secondaryMetaStyle.copyWith(
                fontSize: 13,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: active ? theme.onAccent : theme.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTimelineSelectionBar(
    AdaptivePhotoTheme theme,
    List<LibraryPhotoEntry> allEntries,
  ) {
    final count = _selectedCompositeKeys.length;
    return LiquidGlassContainer(
      theme: theme,
      borderRadius: 999,
      blurSigma: 22,
      fillColor: theme.glassFillElevated,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Row(
        children: <Widget>[
          Text(
            '已选 $count 帧',
            style: AppTheme.secondaryMetaStyle.copyWith(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: theme.textPrimary,
            ),
          ),
          const Spacer(),
          SpringPressable(
            onTap: count == 0
                ? () {}
                : () => _moveSelectedTimelinePhotos(allEntries, theme),
            borderRadius: 999,
            rippleColor: theme.accent,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: count == 0
                    ? theme.accent.withValues(alpha: 0.35)
                    : theme.accent,
              ),
              child: Text(
                '移入相册',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: theme.onAccent,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          SpringPressable(
            onTap: count == 0
                ? () {}
                : () => _deleteSelectedTimelinePhotos(allEntries, theme),
            borderRadius: 999,
            rippleColor: const Color(0xFFFF6B7A),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: const Color(0xFFFF6B7A)
                    .withValues(alpha: count == 0 ? 0.12 : 0.2),
              ),
              child: Text(
                '删除',
                style: TextStyle(
                  fontSize: 12.5,
                  color: count == 0
                      ? theme.textSecondary
                      : const Color(0xFFFF6B7A),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
