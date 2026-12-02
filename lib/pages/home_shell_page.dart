import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';
import '../widgets/album_action_sheets.dart';
import '../widgets/card_swap_stack.dart';
import '../widgets/create_album_sheet.dart';
import '../widgets/gallery_photo_card.dart';
import '../widgets/glass_toast.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/memory_search_sheet.dart';
import '../widgets/photo_zoom_route.dart';
import '../widgets/silk_shader_canvas.dart';
import '../widgets/spring_pressable.dart';
import 'album_page.dart';
import 'memory_player_page.dart';
import 'photo_viewer_page.dart';

enum _HomeTab { albums, timeline }

enum _TimelineFilter {
  all('全部'),
  hearts('心动精选'),
  whispers('有悄悄话');

  const _TimelineFilter(this.label);
  final String label;
}

/// V5 高定画廊双态主壳首页：
/// - 极简杂志刊头（含「相伴 X 天」纪念日、全局回忆搜索、主题氛围切换）
/// - 分类栏目支持点击 & 左右滑动丝滑切换，伴随指示条流淌、景深视差与流光背景插值三重联动动效
/// - 置顶全宽画报 + 智能适配次级画册（≤2 本横向精装叠层宽卡，≥3 本双列无裁切胶片网格）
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

  _HomeTab _activeTab = _HomeTab.albums;
  _TimelineFilter _timelineFilter = _TimelineFilter.all;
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

    if (_activeTab == _HomeTab.albums) {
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
      case _TimelineFilter.all:
        return all;
      case _TimelineFilter.hearts:
        final liked = all.where((entry) {
          final total = entry.photo.initialHearts +
              widget.interactionStore.extraHeartsFor(entry.photo.id);
          return total >= 2;
        }).toList(growable: false);
        if (liked.isNotEmpty) return liked;
        // 若暂时没有高于 1 的心动，回退展示至少有 1 颗心的，保持空态可预期
        return const <LibraryPhotoEntry>[];
      case _TimelineFilter.whispers:
        return all.where((entry) {
          return widget.interactionStore.whispersFor(entry.photo).isNotEmpty;
        }).toList(growable: false);
    }
  }

  List<({String dateLabel, List<LibraryPhotoEntry> entries})> _groupEntriesByDate(
    List<LibraryPhotoEntry> entries,
  ) {
    final map = <String, List<LibraryPhotoEntry>>{};
    for (final entry in entries) {
      map
          .putIfAbsent(entry.photo.dateLabel, () => <LibraryPhotoEntry>[])
          .add(entry);
    }
    return map.entries
        .map((e) => (dateLabel: e.key, entries: e.value))
        .toList(growable: false);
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
        _activeTab = _HomeTab.albums;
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
                  child: _activeTab == _HomeTab.albums
                      ? _buildAlbumsView(context, theme, tilt, safeBottom, tabs)
                      : _buildTimelineView(
                          context,
                          theme,
                          allEntries,
                          filteredTimeline,
                          safeBottom,
                        ),
                ),
                Positioned(
                  left: 18,
                  right: 18,
                  bottom: safeBottom + 14,
                  child: RepaintBoundary(
                    child: _isTimelineSelecting && _activeTab == _HomeTab.timeline
                        ? _buildTimelineSelectionBar(theme, allEntries)
                        : _buildFloatingDock(theme, tilt),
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
    final togetherDays = store.togetherDays;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    final IconData atmosphereIcon = switch (store.themeAtmosphere) {
      ThemeAtmosphere.adaptive => Icons.auto_awesome_outlined,
      ThemeAtmosphere.morningLight => Icons.wb_sunny_outlined,
      ThemeAtmosphere.velvetDark => Icons.dark_mode_outlined,
    };

    return Column(
      key: const ValueKey<String>('home_albums_tab'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // 1. 极简杂志刊头
        SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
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
                          fontSize: 28,
                          letterSpacing: 1.4,
                          color: theme.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Semantics(
                      button: true,
                      label: '搜索回忆',
                      child: SpringPressable(
                        onTap: () => _openSearchSheet(theme),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: LiquidGlassContainer(
                          theme: theme,
                          borderRadius: 999,
                          blurSigma: 0,
                          enableBlur: false,
                          fillColor: theme.glassFillElevated,
                          padding: const EdgeInsets.all(8.5),
                          child: Icon(
                            Icons.search_rounded,
                            size: 18,
                            color: theme.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Semantics(
                      button: true,
                      label: '切换主题氛围',
                      child: SpringPressable(
                        onTap: _cycleAtmosphere,
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: LiquidGlassContainer(
                          theme: theme,
                          borderRadius: 999,
                          blurSigma: 0,
                          enableBlur: false,
                          fillColor: theme.glassFillElevated,
                          padding: const EdgeInsets.all(8.5),
                          child: Icon(
                            atmosphereIcon,
                            size: 18,
                            color: theme.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: <Widget>[
                    Flexible(
                      child: SpringPressable(
                        onTap: () => showCoupleLabelDialog(
                          context,
                          libraryStore: store,
                          theme: theme,
                        ),
                        borderRadius: 8,
                        rippleColor: theme.accent,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: 2,
                            horizontal: 1,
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
                              Flexible(
                                child: Text(
                                  togetherDays != null
                                      ? '${store.coupleLabel} · 相伴 $togetherDays 天'
                                      : store.coupleLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.secondaryMetaStyle.copyWith(
                                    fontSize: 12.5,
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
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '${store.albums.length} 本 · $totalPhotoCount 帧',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.secondaryMetaStyle.copyWith(
                        fontSize: 11.5,
                        color: theme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),

        // 2. 轻盈杂志风分类联动导航（仅局部 44px 刷新）
        SizedBox(
          height: 44,
          child: ValueListenableBuilder<double>(
            valueListenable: _categoryPageValue,
            builder: (context, currentPageValue, _) {
              return ListView(
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.symmetric(horizontal: 20),
                children: <Widget>[
                  for (int i = 0; i < tabs.length; i++)
                    _buildCategoryTab(
                      tabs[i],
                      index: i,
                      currentPageValue: currentPageValue,
                      theme: theme,
                      editable: i > 0,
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
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (mounted) _selectCategoryTab(name, animate: true);
                          });
                        }
                      },
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.add_rounded,
                              size: 14,
                              color: theme.textSecondary,
                            ),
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
              );
            },
          ),
        ),

        const SizedBox(height: 6),

        // 3. 左右滑动切换分类画廊主体（纯 GPU 视差微缩，零全屏 Opacity saveLayer）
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

  Widget _buildCategoryTab(
    String category, {
    required int index,
    required double currentPageValue,
    required AdaptivePhotoTheme theme,
    required bool editable,
  }) {
    final tabKey = _categoryTabKeys.putIfAbsent(category, GlobalKey.new);
    final double delta = index - currentPageValue;
    final double proximity = (1.0 - delta.abs()).clamp(0.0, 1.0);
    final Color labelColor = Color.lerp(
      theme.textSecondary,
      theme.textPrimary,
      proximity,
    )!;
    final double scale = 0.96 + 0.06 * proximity;
    final double indicatorWidth = 20.0 * Curves.easeOutCubic.transform(proximity);
    final double indicatorOffsetX = -delta.clamp(-1.0, 1.0) * 10.0;

    return Padding(
      key: tabKey,
      padding: const EdgeInsets.only(right: 16),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: editable
            ? () => _showCategoryContextMenu(category, theme)
            : null,
        onTap: () {
          V3HapticsBridge.trigger('glass_switch');
          _selectCategoryTab(category, animate: true);
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Transform.scale(
                scale: scale,
                child: Text(
                  category,
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    fontSize: 14,
                    fontWeight: proximity >= 0.55
                        ? FontWeight.w600
                        : FontWeight.w400,
                    color: labelColor,
                  ),
                ),
              ),
              const SizedBox(height: 3),
              Transform.translate(
                offset: Offset(indicatorOffsetX, 0),
                child: Container(
                  width: indicatorWidth,
                  height: 2.5,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(99),
                    color: theme.controlActiveBg.withValues(
                      alpha: proximity.clamp(0.0, 1.0),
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
    final secondaryAlbums =
        filteredAlbums.length > 1 ? filteredAlbums.sublist(1) : const <AlbumModel>[];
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
              child: Padding(
                padding: EdgeInsets.fromLTRB(28, 0, 28, safeBottom + 76),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Icon(
                      Icons.photo_album_outlined,
                      size: 44,
                      color: theme.textSecondary.withValues(alpha: 0.60),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '「$category」里还没有相册',
                      style: AppTheme.chapterQuoteStyle.copyWith(
                        color: theme.textPrimary,
                        fontSize: 16.5,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '新建一本专属影集，把合照与风景按主题收进画廊',
                      textAlign: TextAlign.center,
                      style: AppTheme.secondaryMetaStyle.copyWith(
                        color: theme.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 18),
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
                          color: theme.controlActiveBg,
                        ),
                        child: Text(
                          '创建「$category」相册',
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
            )
          else ...<Widget>[
            const SliverToBoxAdapter(child: SizedBox(height: 6)),
            // 置顶/最新全宽大画报卡
            if (featured != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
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

            // 始终保留横向精装 CardSwap 3D 叠牌画册宽卡
            if (secondaryAlbums.isNotEmpty)
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final album = secondaryAlbums[index];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: _buildHorizontalAlbumCard(
                          album,
                          pageTheme: theme,
                          screenWidth: screenWidth,
                          dpr: dpr,
                          highlightNew:
                              store.recentlyAddedAlbumId == album.albumId,
                        ),
                      );
                    },
                    childCount: secondaryAlbums.length,
                  ),
                ),
              ),

            // 1~2 本相册时的克制补白轻入口
            if (filteredAlbums.length <= 2)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
                  child: SpringPressable(
                    onTap: () => _handleCreateAlbum(theme),
                    borderRadius: 18,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(18),
                        color: theme.cardSurfaceBg.withValues(alpha: 0.65),
                        border: Border.all(color: theme.cardBorderColor),
                      ),
                      child: Row(
                        children: <Widget>[
                          Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: theme.controlActiveBg.withValues(
                                alpha: theme.isLight ? 0.08 : 0.14,
                              ),
                            ),
                            child: Icon(
                              Icons.add_rounded,
                              size: 18,
                              color: theme.textPrimary,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  '收录下一本专属影集',
                                  style: AppTheme.bodyStyle.copyWith(
                                    fontSize: 14,
                                    color: theme.textPrimary,
                                  ),
                                ),
                                Text(
                                  store.coupleSignature,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.secondaryMetaStyle.copyWith(
                                    fontSize: 11.5,
                                    color: theme.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 19,
                            color: theme.textSecondary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            SliverToBoxAdapter(child: SizedBox(height: safeBottom + 104)),
          ],
        ],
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
    final albumTheme = AdaptivePhotoTheme.fromAlbum(
      album,
      atmosphere: widget.libraryStore.themeAtmosphere,
    );
    final cover = album.coverPhotoOrNull;

    Widget card = GestureDetector(
      onLongPress: () => _showAlbumContextMenu(album, albumTheme),
      child: SpringPressable(
        onTap: () => _openAlbum(album),
        borderRadius: 24,
        pressedScale: 0.975,
        rippleColor: albumTheme.accent,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: albumTheme.subtleShadowColor,
                blurRadius: 26,
                spreadRadius: -2,
                offset: const Offset(0, 12),
              ),
              BoxShadow(
                color: albumTheme.photoAmbientGlowColor,
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: AspectRatio(
              aspectRatio: 1.46,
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
                    _buildEmptyCoverPlaceholder(
                      album,
                      albumTheme,
                      showSubtitle: true,
                    ),
                  // 底部护眼渐变层
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[
                            Colors.transparent,
                            Colors.black.withValues(alpha: 0.12),
                            Colors.black.withValues(alpha: 0.66),
                          ],
                          stops: const <double>[0.42, 0.70, 1.0],
                        ),
                      ),
                    ),
                  ),
                  // 精致内高光描边
                  Positioned.fill(
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.24),
                            width: 0.7,
                          ),
                        ),
                      ),
                    ),
                  ),
                  // 左上轻透分类徽章
                  Positioned(
                    top: 13,
                    left: 13,
                    child: LiquidGlassContainer(
                      borderRadius: 999,
                      blurSigma: 0,
                      enableBlur: false,
                      isDark: true,
                      fillColor: const Color(0x96141118),
                      accentOverride: albumTheme.accent,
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
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: Colors.white,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // 底部文字区 + 通透宝石放映钮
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
                                      color: Colors.black.withValues(alpha: 0.45),
                                      blurRadius: 10,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                '${album.date} · ${album.photos.length} 帧记忆',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.secondaryMetaStyle.copyWith(
                                  fontSize: 12,
                                  color: Colors.white.withValues(alpha: 0.88),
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
            borderRadius: 24,
            tintColor: albumTheme.accent,
            child: child!,
          ),
        ),
        child: card,
      );
    }
    return card;
  }

  Widget _buildEmptyCoverPlaceholder(
    AlbumModel album,
    AdaptivePhotoTheme albumTheme, {
    bool showSubtitle = false,
  }) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            albumTheme.surfaceSecondary,
            albumTheme.surfacePrimary,
          ],
        ),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.photo_library_outlined,
              size: showSubtitle ? 40 : 32,
              color: albumTheme.textSecondary.withValues(alpha: 0.72),
            ),
            if (showSubtitle && album.subtitle.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  album.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    color: albumTheme.textSecondary,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 全宽精装横向 CardSwap 3D 叠牌画册宽卡（所有次级相册统一保留）。
  Widget _buildHorizontalAlbumCard(
    AlbumModel album, {
    required AdaptivePhotoTheme pageTheme,
    required double screenWidth,
    required double dpr,
    required bool highlightNew,
  }) {
    final albumTheme = AdaptivePhotoTheme.fromAlbum(
      album,
      atmosphere: widget.libraryStore.themeAtmosphere,
    );
    return _HorizontalAlbumCard(
      key: ValueKey<String>('h_card_${album.albumId}'),
      album: album,
      pageTheme: pageTheme,
      albumTheme: albumTheme,
      screenWidth: screenWidth,
      dpr: dpr,
      highlightNew: highlightNew,
      onOpenAlbum: () => _openAlbum(album),
      onLongPress: () => _showAlbumContextMenu(album, albumTheme),
      onPlayAlbum: () => _playAlbumMemory(album),
    );
  }

  Widget _buildTimelineView(
    BuildContext context,
    AdaptivePhotoTheme theme,
    List<LibraryPhotoEntry> allEntries,
    List<LibraryPhotoEntry> filteredEntries,
    double safeBottom,
  ) {
    final groups = _groupEntriesByDate(filteredEntries);
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final decodeTier = _gridColumns <= 2
        ? PhotoDecodeTier.editorialCard
        : PhotoDecodeTier.microGrid;

    final indexMap = <String, int>{};
    for (var i = 0; i < filteredEntries.length; i++) {
      indexMap[_compositeKey(filteredEntries[i])] = i;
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
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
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
                              '共 ${filteredEntries.length} 帧温柔瞬间',
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 12,
                                color: theme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      LiquidGlassContainer(
                        theme: theme,
                        borderRadius: 999,
                        blurSigma: 0,
                        enableBlur: false,
                        fillColor: theme.glassFillElevated,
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
                                  color: active
                                      ? theme.controlActiveBg
                                      : Colors.transparent,
                                ),
                                child: Text(
                                  '$cols列',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: active
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                    color: active
                                        ? theme.controlActiveFg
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
                          blurSigma: 0,
                          enableBlur: false,
                          fillColor: _isTimelineSelecting
                              ? theme.controlActiveBg
                              : theme.glassFillElevated,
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
                                  ? theme.controlActiveFg
                                  : theme.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  // 心动精选 / 有悄悄话 筛选胶囊
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    child: Row(
                      children: _TimelineFilter.values.map((filter) {
                        final active = _timelineFilter == filter;
                        return Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: SpringPressable(
                            onTap: () {
                              if (_timelineFilter != filter) {
                                V3HapticsBridge.trigger('light_tap');
                                setState(() {
                                  _timelineFilter = filter;
                                  _selectedCompositeKeys.clear();
                                });
                              }
                            },
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 220),
                              curve: Curves.easeOutCubic,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 13,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: active
                                    ? theme.controlActiveBg
                                    : theme.cardSurfaceBg,
                                border: Border.all(
                                  color: active
                                      ? theme.controlActiveBg
                                      : theme.cardBorderColor,
                                ),
                              ),
                              child: Text(
                                filter.label,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: active
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                  color: active
                                      ? theme.controlActiveFg
                                      : theme.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        );
                      }).toList(growable: false),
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
            fillOverscroll: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(32, 0, 32, safeBottom + 76),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(
                    _timelineFilter == _TimelineFilter.all
                        ? Icons.photo_outlined
                        : Icons.auto_awesome_outlined,
                    size: 42,
                    color: theme.textSecondary.withValues(alpha: 0.6),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _timelineFilter == _TimelineFilter.all
                        ? '还没有收入照片'
                        : '暂无符合「${_timelineFilter.label}」的照片',
                    style: AppTheme.chapterQuoteStyle.copyWith(
                      color: theme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  SpringPressable(
                    onTap: () {
                      if (_timelineFilter == _TimelineFilter.all) {
                        _handleQuickImportFromTimeline(theme);
                      } else {
                        setState(() => _timelineFilter = _TimelineFilter.all);
                      }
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
                        _timelineFilter == _TimelineFilter.all
                            ? '导入第一张照片'
                            : '查看全部照片',
                        style: TextStyle(
                          color: theme.controlActiveFg,
                          fontSize: 13.5,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )
        else ...<Widget>[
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
                    final totalHearts =
                        widget.interactionStore.heartCountFor(entry.photo);
                    final hasWhisper =
                        widget.interactionStore.whispersFor(entry.photo).isNotEmpty;

                    return Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        GalleryPhotoCard(
                          photo: entry.photo,
                          provider: provider,
                          theme: theme,
                          lightweight: true,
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
                              final fullIdx = indexMap[cKey] ?? 0;
                              _openTimelineViewer(filteredEntries, fullIdx);
                            }
                          },
                          onLongPress: () {
                            V3HapticsBridge.trigger('light_tap');
                            setState(() {
                              _isTimelineSelecting = true;
                              _selectedCompositeKeys.add(cKey);
                            });
                          },
                        ),
                        if (_gridColumns <= 3 &&
                            !_isTimelineSelecting &&
                            (hasWhisper || totalHearts >= 2))
                          Positioned(
                            right: 6,
                            bottom: 6,
                            child: IgnorePointer(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: Colors.black.withValues(alpha: 0.48),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    if (hasWhisper)
                                      const Icon(
                                        Icons.chat_bubble_outline_rounded,
                                        size: 9.5,
                                        color: Colors.white,
                                      ),
                                    if (hasWhisper && totalHearts >= 2)
                                      const SizedBox(width: 3),
                                    if (totalHearts >= 2)
                                      Icon(
                                        Icons.favorite_rounded,
                                        size: 9.5,
                                        color: theme.accent,
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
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
            blurSigma: 12,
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
                Semantics(
                  button: true,
                  label: '新建或导入',
                  child: SpringPressable(
                    onTap: () => _handleDockPlusPressed(theme),
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: theme.controlActiveBg.withValues(
                          alpha: theme.isLight ? 0.08 : 0.14,
                        ),
                      ),
                      child: Icon(
                        Icons.add_rounded,
                        size: 20,
                        color: theme.textPrimary,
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
          if (tab == _HomeTab.albums) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              final tabs = _categoryTabs(widget.libraryStore);
              final idx =
                  tabs.indexOf(_selectedCategory).clamp(0, tabs.length - 1);
              if (_categoryPageCtrl.hasClients) {
                _categoryPageCtrl.jumpToPage(idx);
              }
              _categoryPageValue.value = idx.toDouble();
            });
          }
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
          color: active ? theme.controlActiveBg : Colors.transparent,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              active ? activeIcon : icon,
              size: 17,
              color: active ? theme.controlActiveFg : theme.textSecondary,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: AppTheme.secondaryMetaStyle.copyWith(
                fontSize: 13,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: active ? theme.controlActiveFg : theme.textPrimary,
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
      blurSigma: 12,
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
                    ? theme.controlActiveBg.withValues(alpha: 0.35)
                    : theme.controlActiveBg,
              ),
              child: Text(
                '移入相册',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: theme.controlActiveFg,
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

class _HorizontalAlbumCard extends StatefulWidget {
  const _HorizontalAlbumCard({
    super.key,
    required this.album,
    required this.pageTheme,
    required this.albumTheme,
    required this.screenWidth,
    required this.dpr,
    required this.highlightNew,
    required this.onOpenAlbum,
    required this.onLongPress,
    required this.onPlayAlbum,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme pageTheme;
  final AdaptivePhotoTheme albumTheme;
  final double screenWidth;
  final double dpr;
  final bool highlightNew;
  final VoidCallback onOpenAlbum;
  final VoidCallback onLongPress;
  final VoidCallback onPlayAlbum;

  @override
  State<_HorizontalAlbumCard> createState() => _HorizontalAlbumCardState();
}

class _HorizontalAlbumCardState extends State<_HorizontalAlbumCard> {
  int _frontIndex = 0;

  @override
  void didUpdateWidget(covariant _HorizontalAlbumCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.album.photos.isEmpty) {
      _frontIndex = 0;
    } else if (_frontIndex >= widget.album.photos.length) {
      _frontIndex = 0;
    }
  }

  String _resolveSnippet() {
    final photos = widget.album.photos;
    if (photos.isNotEmpty) {
      final safeIdx = _frontIndex.clamp(0, photos.length - 1);
      final caption = photos[safeIdx].caption.trim();
      if (caption.isNotEmpty) return caption;
    }
    final sub = widget.album.subtitle.trim();
    if (sub.isNotEmpty) return sub;
    return '轻触翻阅此刻的光影故事';
  }

  @override
  Widget build(BuildContext context) {
    final album = widget.album;
    final pageTheme = widget.pageTheme;
    final albumTheme = widget.albumTheme;
    final photos = album.photos;
    final snippet = _resolveSnippet();
    final bool hasMultiple = photos.length >= 2;
    final String countText = hasMultiple
        ? '${_frontIndex + 1} / ${photos.length} 帧'
        : '${photos.length} 帧记忆';

    Widget card = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: widget.onLongPress,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          color: pageTheme.cardSurfaceBg,
          border: Border.all(color: pageTheme.cardBorderColor),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: pageTheme.subtleShadowColor,
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            // 左侧：Bencho 3D 斜切纵深叠牌（轻点/上下拨切牌，不抢左右滑分类手势）
            CardSwapStack(
              photos: photos,
              theme: pageTheme,
              screenWidth: widget.screenWidth,
              devicePixelRatio: widget.dpr,
              onSingleCardTap: widget.onOpenAlbum,
              onFrontPhotoChanged: (idx) {
                if (!mounted || idx == _frontIndex) return;
                setState(() => _frontIndex = idx);
              },
            ),
            const SizedBox(width: 14),
            // 右侧：分类 + 日期 + 标题 + 随牌联动短句 + 序号 + 快捷放映
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onOpenAlbum,
                child: SizedBox(
                  height: 130,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: albumTheme.accent.withValues(
                                alpha: pageTheme.isLight ? 0.14 : 0.22,
                              ),
                            ),
                            child: Text(
                              album.category,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w500,
                                color: albumTheme.accent,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              album.date,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 11.5,
                                color: pageTheme.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        album.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.chapterQuoteStyle.copyWith(
                          fontSize: 17,
                          fontWeight: FontWeight.w500,
                          color: pageTheme.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 240),
                            layoutBuilder: (currentChild, previousChildren) =>
                                Stack(
                              alignment: Alignment.centerLeft,
                              children: <Widget>[
                                ...previousChildren,
                                ?currentChild,
                              ],
                            ),
                            child: Text(
                              snippet,
                              key: ValueKey<String>(
                                '${album.albumId}_${_frontIndex}_$snippet',
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 12.5,
                                height: 1.4,
                                color: pageTheme.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Flexible(
                                  child: Text(
                                    countText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTheme.secondaryMetaStyle.copyWith(
                                      fontSize: 11.5,
                                      color: pageTheme.textSecondary,
                                    ),
                                  ),
                                ),
                                if (hasMultiple) ...<Widget>[
                                  const SizedBox(width: 5),
                                  Icon(
                                    Icons.layers_outlined,
                                    size: 12,
                                    color: pageTheme.textSecondary.withValues(
                                      alpha: 0.78,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          GestureDetector(
                            onTap: widget.onPlayAlbum,
                            child: Container(
                              width: 30,
                              height: 30,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: pageTheme.controlActiveBg,
                              ),
                              child: Icon(
                                Icons.play_arrow_rounded,
                                size: 17,
                                color: pageTheme.controlActiveFg,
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
          ],
        ),
      ),
    );

    if (widget.highlightNew) {
      card = TweenAnimationBuilder<double>(
        key: ValueKey<String>('new_h_card_${album.albumId}'),
        tween: Tween<double>(begin: 0.94, end: 1.0),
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
}
