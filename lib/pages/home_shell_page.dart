import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';
import '../widgets/album_action_sheets.dart';
import '../widgets/create_album_sheet.dart';
import '../widgets/glass_toast.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/memory_search_sheet.dart';
import '../widgets/photo_zoom_route.dart';
import '../widgets/silk_shader_canvas.dart';
import 'album_page.dart';
import 'home/home_album_cards.dart';
import 'home/home_floating_dock.dart';
import 'home/home_header_bar.dart';
import 'home/home_timeline_view.dart';
import 'home/home_types.dart';
import 'memory_player_page.dart';
import 'photo_viewer_page.dart';

/// V5 高定画廊双态主壳首页：
/// - 极简杂志刊头（含「相伴 X 天」纪念日、全局回忆搜索、主题氛围切换）
/// - 分类栏目支持点击 & 左右滑动丝滑切换，伴随指示条流淌、景深视差与流光背景插值三重联动动效
/// - 置顶全宽画报 + 横向精装 CardSwap 3D 叠牌画册宽卡
/// - 全部时光支持「全部 / 心动精选 / 有悄悄话」筛选与 2/3/4 列切换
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
  final ScrollController _timelineScrollCtrl = ScrollController();
  late final PageController _categoryPageCtrl;
  final ValueNotifier<String?> _hiddenSourcePhotoId = ValueNotifier<String?>(null);
  final Map<String, GlobalKey> _timelineKeys = <String, GlobalKey>{};
  final Map<String, GlobalKey> _categoryTabKeys = <String, GlobalKey>{};

  HomeTab _activeTab = HomeTab.albums;
  TimelineFilter _timelineFilter = TimelineFilter.all;
  String _selectedCategory = '全部';
  final ValueNotifier<double> _categoryPageValue = ValueNotifier<double>(0.0);
  int _gridColumns = 3;

  bool _isTimelineSelecting = false;
  final Set<String> _selectedCompositeKeys = <String>{};

  bool _dockDimmed = false;
  double _lastTimelinePixels = 0.0;
  Timer? _dockRestoreTimer;

  @override
  void initState() {
    super.initState();
    _categoryPageCtrl = PageController(initialPage: 0);
    _categoryPageCtrl.addListener(_onCategoryPageScroll);
    _timelineScrollCtrl.addListener(_onTimelineScroll);
  }

  @override
  void dispose() {
    _dockRestoreTimer?.cancel();
    _categoryPageCtrl
      ..removeListener(_onCategoryPageScroll)
      ..dispose();
    _categoryPageValue.dispose();
    _timelineScrollCtrl
      ..removeListener(_onTimelineScroll)
      ..dispose();
    _hiddenSourcePhotoId.dispose();
    super.dispose();
  }

  List<String> _categoryTabs(AlbumLibraryStore store) =>
      <String>['全部', ...store.categories];

  void _onCategoryPageScroll() {
    if (!_categoryPageCtrl.hasClients || !mounted) return;
    final page = _categoryPageCtrl.page;
    if (page == null) return;
    if ((page - _categoryPageValue.value).abs() > 0.002) {
      _categoryPageValue.value = page;
    }
  }

  void _onTimelineScroll() {
    if (!_timelineScrollCtrl.hasClients) return;
    final pixels = _timelineScrollCtrl.position.pixels;
    final delta = pixels - _lastTimelinePixels;
    _lastTimelinePixels = pixels;
    _handleScrollDelta(delta, pixels);
  }

  void _handleScrollDelta(double delta, double pixels) {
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

  void _scrollCategoryTabIntoView(String category) {
    final key = _categoryTabKeys[category];
    final ctx = key?.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      alignment: 0.45,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  void _selectCategoryTab(String category, {bool animate = true}) {
    final tabs = _categoryTabs(widget.libraryStore);
    final idx = tabs.indexOf(category);
    if (idx < 0) return;

    if (_selectedCategory != category) {
      setState(() => _selectedCategory = category);
    }
    _scrollCategoryTabIntoView(category);

    if (_categoryPageCtrl.hasClients) {
      final current = (_categoryPageCtrl.page ?? idx.toDouble()).round();
      if (current != idx) {
        if (animate && !MediaQuery.disableAnimationsOf(context)) {
          _categoryPageCtrl.animateToPage(
            idx,
            duration: const Duration(milliseconds: 340),
            curve: Curves.easeOutCubic,
          );
        } else {
          _categoryPageCtrl.jumpToPage(idx);
          _categoryPageValue.value = idx.toDouble();
        }
      }
    }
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

  AdaptivePhotoTheme _resolveThemeForCategory(
    String category,
    ThemeAtmosphere atmosphere,
  ) {
    final store = widget.libraryStore;
    final list = store.albumsForCategory(category);
    for (final album in list) {
      if (album.coverPhotoOrNull != null) {
        return AdaptivePhotoTheme.fromAlbum(album, atmosphere: atmosphere);
      }
    }
    for (final album in store.albums) {
      if (album.coverPhotoOrNull != null) {
        return AdaptivePhotoTheme.fromAlbum(album, atmosphere: atmosphere);
      }
    }
    return atmosphere == ThemeAtmosphere.morningLight
        ? AdaptivePhotoTheme.fallbackLight
        : AdaptivePhotoTheme.fallbackDark;
  }

  AdaptivePhotoTheme _resolveCurrentTheme(
    List<LibraryPhotoEntry> filteredEntries, {
    double? categoryPage,
  }) {
    final store = widget.libraryStore;
    final atmosphere = store.themeAtmosphere;

    if (_activeTab == HomeTab.albums) {
      final tabs = _categoryTabs(store);
      if (tabs.isEmpty) {
        return atmosphere == ThemeAtmosphere.morningLight
            ? AdaptivePhotoTheme.fallbackLight
            : AdaptivePhotoTheme.fallbackDark;
      }
      final maxIdx = (tabs.length - 1).toDouble();
      final double fallbackIdx = tabs.indexOf(_selectedCategory).clamp(0, tabs.length - 1).toDouble();
      final pos = (categoryPage ?? fallbackIdx).clamp(0.0, maxIdx);
      final idxA = pos.floor();
      final idxB = pos.ceil().clamp(0, tabs.length - 1);
      final t = pos - idxA;
      final themeA = _resolveThemeForCategory(tabs[idxA], atmosphere);
      if (idxA == idxB || t <= 0.001) {
        return themeA;
      }
      final themeB = _resolveThemeForCategory(tabs[idxB], atmosphere);
      return AdaptivePhotoTheme.lerp(themeA, themeB, t);
    }

    if (filteredEntries.isNotEmpty) {
      return AdaptivePhotoTheme.fromPhoto(
        filteredEntries.first.photo,
        atmosphere: atmosphere,
      );
    }
    final all = store.allPhotoEntries();
    if (all.isNotEmpty) {
      return AdaptivePhotoTheme.fromPhoto(
        all.first.photo,
        atmosphere: atmosphere,
      );
    }
    return atmosphere == ThemeAtmosphere.morningLight
        ? AdaptivePhotoTheme.fallbackLight
        : AdaptivePhotoTheme.fallbackDark;
  }

  List<LibraryPhotoEntry> _filteredTimelineEntries(List<LibraryPhotoEntry> all) {
    switch (_timelineFilter) {
      case TimelineFilter.all:
        return all;
      case TimelineFilter.hearts:
        final liked = all.where((entry) {
          final total = entry.photo.initialHearts +
              widget.interactionStore.extraHeartsFor(entry.photo.id);
          return total >= 2;
        }).toList(growable: false);
        if (liked.isNotEmpty) return liked;
        // 若暂时没有高于 1 的心动，回退展示至少有 1 颗心的，保持空态可预期
        return const <LibraryPhotoEntry>[];
      case TimelineFilter.whispers:
        return all.where((entry) {
          return widget.interactionStore.whispersFor(entry.photo).isNotEmpty;
        }).toList(growable: false);
    }
  }

  void _cycleAtmosphere() {
    V3HapticsBridge.trigger('glass_switch');
    final next = widget.libraryStore.cycleThemeAtmosphere();
    if (!mounted) return;
    final theme = _resolveCurrentTheme(
      _filteredTimelineEntries(widget.libraryStore.allPhotoEntries()),
    );
    final IconData icon = switch (next) {
      ThemeAtmosphere.adaptive => Icons.auto_awesome_outlined,
      ThemeAtmosphere.morningLight => Icons.wb_sunny_outlined,
      ThemeAtmosphere.velvetDark => Icons.dark_mode_outlined,
    };
    GlassToast.show(
      context,
      '画廊氛围 · ${next.label}',
      theme: theme,
      icon: icon,
    );
  }

  void _openSearchSheet(AdaptivePhotoTheme theme) {
    showMemorySearchSheet(
      context,
      libraryStore: widget.libraryStore,
      interactionStore: widget.interactionStore,
      theme: theme,
      onOpenAlbum: _openAlbum,
      onOpenPhoto: (entries, index) {
        _openPhotoEntriesViewer(entries, index, resolveRect: null);
      },
    );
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
      GlassToast.show(
        context,
        '这本相册里还没有照片，先添几张进来吧',
        theme: _resolveCurrentTheme(
          _filteredTimelineEntries(widget.libraryStore.allPhotoEntries()),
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
        _activeTab = HomeTab.albums;
      });
      if (_selectedCategory != '全部' &&
          _selectedCategory != created.category) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _selectCategoryTab(created.category, animate: true);
          }
        });
      }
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
    if (_activeTab == HomeTab.timeline) {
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
              blurSigma: 12,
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
      if (name != null && widget.libraryStore.addCategory(name)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _selectCategoryTab(name, animate: true);
        });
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
              blurSigma: 12,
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
      if (renamed != null &&
          widget.libraryStore.renameCategory(category, renamed)) {
        if (_selectedCategory == category) {
          setState(() => _selectedCategory = renamed);
        }
      }
    } else if (action == 'delete') {
      widget.libraryStore.deleteCategory(category);
      if (_selectedCategory == category) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _selectCategoryTab('全部', animate: true);
        });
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
              blurSigma: 12,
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
    List<LibraryPhotoEntry> entries,
    int index,
  ) {
    return _openPhotoEntriesViewer(
      entries,
      index,
      resolveRect: _resolveTimelineRect,
    );
  }

  Future<void> _openPhotoEntriesViewer(
    List<LibraryPhotoEntry> entries,
    int index, {
    required Rect? Function(String photoId)? resolveRect,
  }) async {
    if (entries.isEmpty || index < 0 || index >= entries.length) return;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final tier = _gridColumns <= 2
        ? PhotoDecodeTier.editorialCard
        : PhotoDecodeTier.microGrid;

    final thumbProviders = <String, ImageProvider>{};
    for (final entry in entries) {
      thumbProviders[entry.photo.id] = PhotoImageProviders.forTier(
        entry.photo.assetPath,
        tier: tier,
        logicalScreenWidth: screenWidth / _gridColumns,
        devicePixelRatio: dpr,
      );
    }

    final initial = entries[index].photo;
    final handle = PhotoZoomHandle(
      initialPhoto: initial,
      initialProvider: thumbProviders[initial.id]!,
      sourceRadius: 10.0,
    );

    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      PhotoZoomRoute(
        handle: handle,
        resolveSourceRect: resolveRect ?? (_) => null,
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

  Future<void> _batchEditSelectedTimelinePhotos(
    List<LibraryPhotoEntry> allEntries,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedCompositeKeys.isEmpty) return;
    final selectedEntries = allEntries
        .where((e) => _selectedCompositeKeys.contains(_compositeKey(e)))
        .toList(growable: false);
    if (selectedEntries.isEmpty) return;

    final result = await showBatchEditPhotosMetaDialog(
      context,
      theme: theme,
      selectedCount: selectedEntries.length,
      initialDateLabel: selectedEntries.first.photo.dateLabel,
    );
    if (result == null || !mounted) return;

    final groupedByAlbum = <String, List<String>>{};
    for (final entry in selectedEntries) {
      groupedByAlbum
          .putIfAbsent(entry.album.albumId, () => <String>[])
          .add(entry.photo.id);
    }
    final updated = widget.libraryStore.batchUpdatePhotosMeta(
      albumPhotoIds: groupedByAlbum,
      location: result.location,
      dateLabel: result.dateLabel,
    );
    setState(() {
      _selectedCompositeKeys.clear();
      _isTimelineSelecting = false;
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
    final removed = await performAlbumDeletion(
      context,
      widget.libraryStore,
      () => widget.libraryStore.deletePhotoBatch(groupedByFrom),
    );
    if (removed && mounted) {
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
        widget.interactionStore.totalExtraHeartsNotifier,
      ]),
      builder: (context, _) {
        final store = widget.libraryStore;
        final tabs = _categoryTabs(store);
        if (!tabs.contains(_selectedCategory)) {
          _selectedCategory = '全部';
          _categoryPageValue.value = 0.0;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _categoryPageCtrl.hasClients) {
              _categoryPageCtrl.jumpToPage(0);
            }
          });
        }

        final allEntries = store.allPhotoEntries();
        final filteredTimeline = _filteredTimelineEntries(allEntries);
        final theme = _resolveCurrentTheme(filteredTimeline);
        const tilt = Offset.zero;
        final safeBottom = MediaQuery.paddingOf(context).bottom;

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
            backgroundColor: theme.canvasBase,
            body: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                Positioned.fill(
                  child: RepaintBoundary(
                    child: ValueListenableBuilder<double>(
                      valueListenable: _categoryPageValue,
                      builder: (context, pageVal, _) {
                        final liveBgTheme = _resolveCurrentTheme(
                          filteredTimeline,
                          categoryPage: pageVal,
                        );
                        return SilkShaderCanvas(
                          theme: liveBgTheme,
                          animate: false,
                          tyndallIntensity: 0.58,
                        );
                      },
                    ),
                  ),
                ),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 260),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  child: _activeTab == HomeTab.albums
                      ? _buildAlbumsView(context, theme, tilt, safeBottom, tabs)
                      : HomeTimelineView(
                          scrollController: _timelineScrollCtrl,
                          theme: theme,
                          interactionStore: widget.interactionStore,
                          filteredEntries: filteredTimeline,
                          gridColumns: _gridColumns,
                          timelineFilter: _timelineFilter,
                          isSelecting: _isTimelineSelecting,
                          selectedCompositeKeys: _selectedCompositeKeys,
                          hiddenSourcePhotoId: _hiddenSourcePhotoId,
                          safeBottom: safeBottom,
                          compositeKeyFor: _compositeKey,
                          keyForPhotoId: _keyForTimelinePhoto,
                          onGridColumnsChanged: (cols) =>
                              setState(() => _gridColumns = cols),
                          onToggleSelecting: () => setState(() {
                            _isTimelineSelecting = !_isTimelineSelecting;
                            if (!_isTimelineSelecting) {
                              _selectedCompositeKeys.clear();
                            }
                          }),
                          onFilterChanged: (filter) => setState(() {
                            _timelineFilter = filter;
                            _selectedCompositeKeys.clear();
                          }),
                          onEmptyActionTap: () {
                            if (_timelineFilter == TimelineFilter.all) {
                              _handleQuickImportFromTimeline(theme);
                            } else {
                              setState(
                                () => _timelineFilter = TimelineFilter.all,
                              );
                            }
                          },
                          onToggleSelectEntry: (cKey, selected) => setState(() {
                            if (selected) {
                              _selectedCompositeKeys.remove(cKey);
                            } else {
                              _selectedCompositeKeys.add(cKey);
                            }
                          }),
                          onStartSelectEntry: (cKey) => setState(() {
                            _isTimelineSelecting = true;
                            _selectedCompositeKeys.add(cKey);
                          }),
                          onOpenPhoto: _openTimelineViewer,
                        ),
                ),
                Positioned(
                  left: 18,
                  right: 18,
                  bottom: safeBottom + 14,
                  child: RepaintBoundary(
                    child: _isTimelineSelecting &&
                            _activeTab == HomeTab.timeline
                        ? HomeTimelineSelectionBar(
                            theme: theme,
                            selectedCount: _selectedCompositeKeys.length,
                            onBatchEditPressed: () =>
                                _batchEditSelectedTimelinePhotos(
                                  allEntries,
                                  theme,
                                ),
                            onMovePressed: () =>
                                _moveSelectedTimelinePhotos(allEntries, theme),
                            onDeletePressed: () =>
                                _deleteSelectedTimelinePhotos(
                                  allEntries,
                                  theme,
                                ),
                          )
                        : HomeFloatingDock(
                            theme: theme,
                            tilt: tilt,
                            activeTab: _activeTab,
                            dimmed: _dockDimmed,
                            onPlusPressed: () => _handleDockPlusPressed(theme),
                            onSelectTab: (tab) {
                              setState(() {
                                _activeTab = tab;
                                _dockDimmed = false;
                                if (tab != HomeTab.timeline) {
                                  _isTimelineSelecting = false;
                                  _selectedCompositeKeys.clear();
                                }
                              });
                              if (tab == HomeTab.albums) {
                                WidgetsBinding.instance.addPostFrameCallback((
                                  _,
                                ) {
                                  if (!mounted) return;
                                  final currentTabs = _categoryTabs(
                                    widget.libraryStore,
                                  );
                                  final idx = currentTabs
                                      .indexOf(_selectedCategory)
                                      .clamp(0, currentTabs.length - 1);
                                  if (_categoryPageCtrl.hasClients) {
                                    _categoryPageCtrl.jumpToPage(idx);
                                  }
                                  _categoryPageValue.value = idx.toDouble();
                                });
                              }
                            },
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

  Widget _buildAlbumsView(
    BuildContext context,
    AdaptivePhotoTheme theme,
    Offset tilt,
    double safeBottom,
    List<String> tabs,
  ) {
    final store = widget.libraryStore;
    final totalPhotoCount = store.allPhotoEntries().length;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return Column(
      key: const ValueKey<String>('home_albums_tab'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        HomeMagazineHeader(
          theme: theme,
          atmosphere: store.themeAtmosphere,
          coupleLabel: store.coupleLabel,
          togetherDays: store.togetherDays,
          albumCount: store.albums.length,
          totalPhotoCount: totalPhotoCount,
          onSearchTap: () => _openSearchSheet(theme),
          onAtmosphereTap: _cycleAtmosphere,
          onCoupleProfileTap: () => showCoupleLabelDialog(
            context,
            libraryStore: store,
            theme: theme,
          ),
        ),
        HomeCategoryTabBar(
          tabs: tabs,
          categoryPageValue: _categoryPageValue,
          categoryTabKeys: _categoryTabKeys,
          theme: theme,
          onSelectCategory: (cat) => _selectCategoryTab(cat, animate: true),
          onLongPressCategory: (cat) => _showCategoryContextMenu(cat, theme),
          onAddCategoryTap: () async {
            final name = await showCategoryNameDialog(context, theme: theme);
            if (name != null && store.addCategory(name)) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _selectCategoryTab(name, animate: true);
              });
            }
          },
        ),
        const SizedBox(height: 6),
        Expanded(
          child: PageView.builder(
            controller: _categoryPageCtrl,
            physics: const BouncingScrollPhysics(),
            itemCount: tabs.length,
            onPageChanged: (idx) {
              if (idx < 0 || idx >= tabs.length) return;
              final cat = tabs[idx];
              if (_selectedCategory != cat) {
                V3HapticsBridge.trigger('glass_switch');
                setState(() => _selectedCategory = cat);
              }
              _scrollCategoryTabIntoView(cat);
            },
            itemBuilder: (context, index) {
              final category = tabs[index];
              final pageChild = RepaintBoundary(
                child: _buildCategoryGalleryPage(
                  context,
                  category: category,
                  theme: theme,
                  tilt: tilt,
                  safeBottom: safeBottom,
                ),
              );

              if (reduceMotion) {
                return pageChild;
              }

              return AnimatedBuilder(
                animation: _categoryPageCtrl,
                builder: (context, child) {
                  final double current = (_categoryPageCtrl.hasClients &&
                          _categoryPageCtrl.position.haveDimensions)
                      ? (_categoryPageCtrl.page ?? _categoryPageValue.value)
                      : _categoryPageValue.value;
                  final double delta = index - current;
                  final double absDelta = delta.abs().clamp(0.0, 1.0);
                  final double scale = 1.0 - absDelta * 0.038;
                  final double parallaxX = -delta * 18.0;

                  return Transform.translate(
                    offset: Offset(parallaxX, 0),
                    child: Transform.scale(
                      scale: scale,
                      alignment: Alignment.center,
                      child: child,
                    ),
                  );
                },
                child: pageChild,
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildCategoryGalleryPage(
    BuildContext context, {
    required String category,
    required AdaptivePhotoTheme theme,
    required Offset tilt,
    required double safeBottom,
  }) {
    final store = widget.libraryStore;
    final filteredAlbums = store.albumsForCategory(category);
    final featured = filteredAlbums.isNotEmpty ? filteredAlbums.first : null;
    final secondaryAlbums = filteredAlbums.length > 1
        ? filteredAlbums.sublist(1)
        : const <AlbumModel>[];
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);

    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (notification) {
        if (notification.metrics.axis == Axis.vertical &&
            notification.scrollDelta != null) {
          _handleScrollDelta(
            notification.scrollDelta!,
            notification.metrics.pixels,
          );
        }
        return false;
      },
      child: CustomScrollView(
        key: PageStorageKey<String>('cat_scroll_$category'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: <Widget>[
          if (filteredAlbums.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              fillOverscroll: false,
              child: HomeEmptyCategoryState(
                category: category,
                theme: theme,
                safeBottom: safeBottom,
                onCreateAlbum: () => _handleCreateAlbum(theme),
              ),
            )
          else ...<Widget>[
            const SliverToBoxAdapter(child: SizedBox(height: 6)),
            if (featured != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                  child: Builder(
                    builder: (_) {
                      final featuredTheme = AdaptivePhotoTheme.fromAlbum(
                        featured,
                        atmosphere: store.themeAtmosphere,
                      );
                      return HomeFeaturedAlbumCard(
                        album: featured,
                        albumTheme: featuredTheme,
                        screenWidth: screenWidth,
                        dpr: dpr,
                        tilt: tilt,
                        highlightNew:
                            store.recentlyAddedAlbumId == featured.albumId,
                        onOpenAlbum: () => _openAlbum(featured),
                        onLongPress: () =>
                            _showAlbumContextMenu(featured, featuredTheme),
                        onPlayAlbum: () => _playAlbumMemory(featured),
                      );
                    },
                  ),
                ),
              ),
            if (secondaryAlbums.isNotEmpty)
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final album = secondaryAlbums[index];
                      final albumTheme = AdaptivePhotoTheme.fromAlbum(
                        album,
                        atmosphere: store.themeAtmosphere,
                      );
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: HomeHorizontalAlbumCard(
                          key: ValueKey<String>('h_card_${album.albumId}'),
                          album: album,
                          pageTheme: theme,
                          albumTheme: albumTheme,
                          screenWidth: screenWidth,
                          dpr: dpr,
                          highlightNew:
                              store.recentlyAddedAlbumId == album.albumId,
                          onOpenAlbum: () => _openAlbum(album),
                          onLongPress: () =>
                              _showAlbumContextMenu(album, albumTheme),
                          onPlayAlbum: () => _playAlbumMemory(album),
                        ),
                      );
                    },
                    childCount: secondaryAlbums.length,
                  ),
                ),
              ),
            if (filteredAlbums.length <= 2)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
                  child: HomeCreateAlbumInlineTile(
                    theme: theme,
                    coupleSignature: store.coupleSignature,
                    onTap: () => _handleCreateAlbum(theme),
                  ),
                ),
              ),
            SliverToBoxAdapter(child: SizedBox(height: safeBottom + 104)),
          ],
        ],
      ),
    );
  }
}
