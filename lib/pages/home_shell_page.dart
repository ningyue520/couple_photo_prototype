import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../utils/image_providers.dart';
import '../widgets/album_action_sheets.dart';
import '../widgets/create_album_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/gallery_settings_sheet.dart';
import '../widgets/glass_toast.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/memory_search_sheet.dart';
import '../widgets/photo_zoom_route.dart';
import '../widgets/silk_shader_canvas.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';
import '../widgets/theme_palette_sheet.dart';
import 'album_page.dart';
import 'home/home_album_cards.dart';
import 'home/home_floating_dock.dart';
import 'home/home_header_bar.dart';
import 'home/home_memories_capsule.dart';
import 'home/home_timeline_view.dart';
import 'home/home_types.dart';
import 'memory_player_page.dart';
import 'motion_moments_page.dart';
import 'photo_viewer_page.dart';

/// V5 高定画廊双态主壳首页：
/// - 极简杂志刊头（含「相伴 X 天」纪念日、全局回忆搜索、主题氛围切换）
/// - 分类栏目支持点击 & 左右滑动丝滑切换，伴随指示条流淌、景深视差与流光背景插值三重联动动效
/// - 置顶全宽画报 + 横向精装 CardSwap 3D 叠牌画册宽卡
/// - 全部时光支持「全部 / 动态照片 / 静态照片 / 心动精选 / 有悄悄话」筛选与 2/3/4 列切换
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
  final ValueNotifier<String?> _hiddenSourcePhotoId = ValueNotifier<String?>(null);
  final ValueNotifier<bool> _dockDimmed = ValueNotifier<bool>(false);

  HomeTab _activeTab = HomeTab.albums;
  int _tabSwitchEpoch = 0;
  TimelineFilter _timelineFilter = TimelineFilter.all;
  String _selectedCategory = '全部';
  final ValueNotifier<double> _categoryPageValue = ValueNotifier<double>(0.0);
  int _gridColumns = 3;

  bool _isTimelineSelecting = false;
  final Set<String> _selectedCompositeKeys = <String>{};

  Timer? _dockRestoreTimer;

  @override
  void dispose() {
    _dockRestoreTimer?.cancel();
    _categoryPageValue.dispose();
    _hiddenSourcePhotoId.dispose();
    _dockDimmed.dispose();
    super.dispose();
  }

  List<String> _categoryTabs(AlbumLibraryStore store) =>
      <String>['全部', ...store.categories];

  void _handleScrollDelta(double delta, double pixels) {
    if (delta > 6 && pixels > 40) {
      if (!_dockDimmed.value && mounted) {
        _dockDimmed.value = true;
      }
      _scheduleDockRestore();
    } else if (delta < -6) {
      if (_dockDimmed.value && mounted) {
        _dockDimmed.value = false;
      }
      _dockRestoreTimer?.cancel();
    } else if (_dockDimmed.value) {
      _scheduleDockRestore();
    }
  }

  void _scheduleDockRestore() {
    _dockRestoreTimer?.cancel();
    _dockRestoreTimer = Timer(const Duration(milliseconds: 280), () {
      if (mounted && _dockDimmed.value) {
        _dockDimmed.value = false;
      }
    });
  }

  void _selectCategoryTab(String category) {
    final tabs = _categoryTabs(widget.libraryStore);
    final idx = tabs.indexOf(category);
    if (idx < 0) return;

    if (_selectedCategory != category) {
      setState(() => _selectedCategory = category);
    }
  }

  String _compositeKey(LibraryPhotoEntry entry) =>
      '${entry.album.albumId}::${entry.photo.id}';

  GalleryThemeId _effectiveThemeId(AlbumLibraryStore store) {
    if (store.themeAtmosphere == ThemeAtmosphere.velvetDark) {
      return GalleryThemeId.eveningCinema;
    }
    return store.galleryTheme;
  }

  AdaptivePhotoTheme _resolveThemeForCategory(
    String category,
    ThemeAtmosphere atmosphere,
  ) {
    final store = widget.libraryStore;
    final themeId = _effectiveThemeId(store);
    final ambient = store.ambientTintEnabled;
    final list = store.albumsForCategory(category);
    for (final album in list) {
      if (album.coverPhotoOrNull != null) {
        return AdaptivePhotoTheme.fromAlbumWithPack(
          album,
          themeId: themeId,
          ambientTintEnabled: ambient,
        );
      }
    }
    for (final album in store.albums) {
      if (album.coverPhotoOrNull != null) {
        return AdaptivePhotoTheme.fromAlbumWithPack(
          album,
          themeId: themeId,
          ambientTintEnabled: ambient,
        );
      }
    }
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: themeId,
      ambientTintEnabled: false,
    );
  }

  AdaptivePhotoTheme _resolveCurrentTheme(
    List<LibraryPhotoEntry> filteredEntries, {
    double? categoryPage,
  }) {
    final store = widget.libraryStore;
    final atmosphere = store.themeAtmosphere;
    final themeId = _effectiveThemeId(store);
    final ambient = store.ambientTintEnabled;

    if (_activeTab == HomeTab.albums) {
      final tabs = _categoryTabs(store);
      if (tabs.isEmpty) {
        return AdaptivePhotoTheme.fromGalleryTheme(
          themeId: themeId,
          ambientTintEnabled: false,
        );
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
      return AdaptivePhotoTheme.fromGalleryTheme(
        themeId: themeId,
        photo: filteredEntries.first.photo,
        ambientTintEnabled: ambient,
      );
    }
    final all = store.allPhotoEntries();
    if (all.isNotEmpty) {
      return AdaptivePhotoTheme.fromGalleryTheme(
        themeId: themeId,
        photo: all.first.photo,
        ambientTintEnabled: ambient,
      );
    }
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: themeId,
      ambientTintEnabled: false,
    );
  }

  List<LibraryPhotoEntry> _filteredTimelineEntries(List<LibraryPhotoEntry> all) {
    switch (_timelineFilter) {
      case TimelineFilter.all:
        return all;
      case TimelineFilter.motion:
        return all.where((entry) => entry.photo.isMotion).toList(growable: false);
      case TimelineFilter.still:
        return all
            .where((entry) => !entry.photo.isMotion)
            .toList(growable: false);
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

  void _openThemePaletteSheet(AdaptivePhotoTheme theme) {
    showThemePaletteSheet(
      context,
      libraryStore: widget.libraryStore,
      theme: theme,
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
      GalleryPageRoute<void>(
        builder: (_) => AlbumPage(
          albumId: album.albumId,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
        ),
      ),
    );
  }

  Future<void> _openMotionMoments() async {
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => MotionMomentsPage(
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
        ),
      ),
    );
  }

  Future<void> _openSettingsSheet(AdaptivePhotoTheme theme) async {
    await showGallerySettingsSheet(
      context,
      libraryStore: widget.libraryStore,
      interactionStore: widget.interactionStore,
      theme: theme,
      onRestored: () {
        if (!mounted) return;
        setState(() {
          _isTimelineSelecting = false;
          _selectedCompositeKeys.clear();
          _timelineFilter = TimelineFilter.all;
          _selectedCategory = '全部';
        });
        _categoryPageValue.value = 0.0;
      },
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
          libraryStore: widget.libraryStore,
        ),
      ),
    );
  }

  Future<void> _playCapsuleMemory(MemoriesCapsulePayload capsule) async {
    if (capsule.entries.isEmpty) return;
    final photos = capsule.entries.map((e) => e.photo).toList(growable: false);
    final firstPhoto = photos.first;
    final closingLine = switch (capsule.kind) {
      MemoriesCapsuleKind.combined => '年年今日，相伴如初，每一帧都值得再看一遍',
      MemoriesCapsuleKind.onThisDay => '往年今日的风与光线，此刻依然温柔如初',
      MemoriesCapsuleKind.milestone => '走过的每一天，都写进了只属于你们的星河里',
    };
    final virtualAlbum = AlbumModel(
      albumId: 'virtual_capsule_${capsule.dateKey}',
      title: capsule.title,
      date: capsule.dateKey,
      subtitle: capsule.subtitle,
      coupleLabel: widget.libraryStore.coupleLabel,
      coverPhotoId: firstPhoto.id,
      closingLine: closingLine,
      photos: photos,
      category: capsule.badgeLabel,
    );
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => MemoryPlayerPage(
          album: virtualAlbum,
          store: widget.interactionStore,
        ),
      ),
    );
  }

  Future<void> _handleCreateAlbum(AdaptivePhotoTheme theme) async {
    final String? preselectedCategory =
        _selectedCategory != '全部' &&
                widget.libraryStore.categories.contains(_selectedCategory)
            ? _selectedCategory
            : null;
    final created = await showCreateOrEditAlbumSheet(
      context,
      libraryStore: widget.libraryStore,
      theme: theme,
      initialCategory: preselectedCategory,
    );
    if (created != null && mounted) {
      if (_activeTab != HomeTab.albums) {
        setState(() {
          _activeTab = HomeTab.albums;
        });
      }
      if (_selectedCategory != '全部' &&
          _selectedCategory != created.category) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _selectCategoryTab(created.category);
          }
        });
      }
    }
  }

  Future<void> _handleQuickImportFromTimeline(AdaptivePhotoTheme theme) async {
    final records = await showImportPhotosSheet(
      context,
      theme: theme,
      spaceSaver: widget.libraryStore.spaceSaverEnabled,
    );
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
                        onTap: () =>
                            Navigator.of(sheetCtx).pop('import_photos'),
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
          if (mounted) _selectCategoryTab(name);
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
                theme: theme,
                fillColor: theme.glassFillElevated,
                borderRadius: 24,
                blurSigma: 12,
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 10,
                        ),
                        child: Text(
                          '管理分类 · $category',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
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
                          leading: Icon(
                            Icons.delete_outline_rounded,
                            color: theme.dangerColor,
                          ),
                          title: Text(
                            '删除此分类',
                            style: TextStyle(color: theme.dangerColor),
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
          if (mounted) _selectCategoryTab('全部');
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
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 10,
                        ),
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
                        leading: Icon(
                          Icons.delete_outline_rounded,
                          color: theme.dangerColor,
                        ),
                        title: Text(
                          '删除此相册',
                          style: TextStyle(color: theme.dangerColor),
                        ),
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
      final records = await showImportPhotosSheet(
        context,
        theme: theme,
        spaceSaver: widget.libraryStore.spaceSaverEnabled,
      );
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
              child: Text('确认删除',
                  style: TextStyle(color: theme.dangerColor)),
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
      thumbProviders[entry.photo.id] = PhotoImageProviders.stillForTier(
        entry.photo.assetPath,
        tier: tier,
        logicalScreenWidth: screenWidth / _gridColumns,
        devicePixelRatio: dpr,
        isAnimated: entry.photo.isAnimatedImage,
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
            child: Text('删除', style: TextStyle(color: theme.dangerColor)),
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
        } else if (_activeTab != HomeTab.albums) {
          final expectedIdx = tabs.indexOf(_selectedCategory);
          if (expectedIdx >= 0) {
            _categoryPageValue.value = expectedIdx.toDouble();
          }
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
                        return Stack(
                          fit: StackFit.expand,
                          children: <Widget>[
                            SilkShaderCanvas(
                              theme: liveBgTheme,
                              animate: false,
                              tyndallIntensity: 0.28,
                            ),
                            AnimatedSwitcher(
                              duration: Duration(
                                milliseconds:
                                    MediaQuery.disableAnimationsOf(context)
                                    ? 120
                                    : 420,
                              ),
                              switchInCurve: Curves.easeOutCubic,
                              switchOutCurve: Curves.easeInCubic,
                              child: SurfaceTextureLayer(
                                key: ValueKey<GalleryThemeId>(
                                  liveBgTheme.pack.id,
                                ),
                                theme: liveBgTheme,
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
                AnimatedSwitcher(
                  duration: AppMotion.reduceMotionOf(context)
                      ? AppMotion.reducedMotionFade
                      : const Duration(milliseconds: 260),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  child: KeyedSubtree(
                    key: ValueKey<String>(
                      'home_tab_${_activeTab.name}_$_tabSwitchEpoch',
                    ),
                    child: _activeTab == HomeTab.albums
                        ? _HomeAlbumsTabView(
                            tabs: tabs,
                            selectedCategory: _selectedCategory,
                            categoryPageValue: _categoryPageValue,
                            theme: theme,
                            atmosphere: store.themeAtmosphere,
                            coupleLabel: store.coupleLabel,
                            togetherDays: store.togetherDays,
                            albumCount: store.albums.length,
                            totalPhotoCount: allEntries.length,
                            onSearchTap: () => _openSearchSheet(theme),
                            onAtmosphereTap: () =>
                                _openThemePaletteSheet(theme),
                            onSettingsTap: () => _openSettingsSheet(theme),
                            onCoupleProfileTap: () => showCoupleLabelDialog(
                              context,
                              libraryStore: store,
                              theme: theme,
                            ),
                            onSelectCategory: (cat) => _selectCategoryTab(cat),
                            onLongPressCategory: (cat) =>
                                _showCategoryContextMenu(cat, theme),
                            onAddCategoryTap: () async {
                              final name = await showCategoryNameDialog(
                                context,
                                theme: theme,
                              );
                              if (name != null && store.addCategory(name)) {
                                WidgetsBinding.instance.addPostFrameCallback((
                                  _,
                                ) {
                                  if (mounted) _selectCategoryTab(name);
                                });
                              }
                            },
                            onPageCategoryChanged: (cat) {
                              if (_selectedCategory != cat) {
                                setState(() => _selectedCategory = cat);
                              }
                            },
                            pageBuilder: (ctx, category) =>
                                _buildCategoryGalleryPage(
                              ctx,
                              category: category,
                              theme: theme,
                              tilt: tilt,
                              safeBottom: safeBottom,
                            ),
                          )
                        : HomeTimelineView(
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
                            onScrollMetricsChanged: _handleScrollDelta,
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
                            onOpenPhotoWithRect:
                                (entries, index, resolveRect) =>
                                    _openPhotoEntriesViewer(
                              entries,
                              index,
                              resolveRect: resolveRect,
                            ),
                          ),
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
                        : ValueListenableBuilder<bool>(
                            valueListenable: _dockDimmed,
                            builder: (context, dimmed, _) {
                              return HomeFloatingDock(
                                theme: theme,
                                tilt: tilt,
                                activeTab: _activeTab,
                                dimmed: dimmed,
                                onPlusPressed: () =>
                                    _handleDockPlusPressed(theme),
                                onSelectTab: (tab) {
                                  if (_activeTab == tab) return;
                                  _dockDimmed.value = false;
                                  setState(() {
                                    _activeTab = tab;
                                    _tabSwitchEpoch += 1;
                                    if (tab != HomeTab.timeline) {
                                      _isTimelineSelecting = false;
                                      _selectedCompositeKeys.clear();
                                    }
                                  });
                                },
                              );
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
    final today = DateTime.now();
    final capsule = category == '全部'
        ? store.resolveTodayCapsule(
            now: today,
            heartCountFor: widget.interactionStore.heartCountFor,
            whisperCountFor: (p) =>
                widget.interactionStore.whispersFor(p).length,
          )
        : null;
    final capsuleDismissed =
        capsule != null && store.isCapsuleDismissedOn(today);
    final motionEntries = category == '全部' && store.motionPhotoCount > 0
        ? store.allMotionPhotoEntries()
        : const <LibraryPhotoEntry>[];
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);

    Widget buildCapsuleWidget(MemoriesCapsulePayload payload) {
      return HomeMemoriesCapsule(
        payload: payload,
        dismissed: capsuleDismissed,
        theme: theme,
        screenWidth: screenWidth,
        dpr: dpr,
        onTapCard: () {
          if (payload.entries.isNotEmpty) {
            _openPhotoEntriesViewer(payload.entries, 0, resolveRect: null);
          }
        },
        onPlayTap: () => _playCapsuleMemory(payload),
        onDismissTap: () {
          V3HapticsBridge.trigger('light_tap');
          store.dismissCapsuleForDate(today);
        },
        onExpandTap: () {
          V3HapticsBridge.trigger('light_tap');
          store.expandCapsule();
        },
      );
    }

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
          if (filteredAlbums.isEmpty) ...<Widget>[
            if (capsule != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 6, 20, 12),
                  child: buildCapsuleWidget(capsule),
                ),
              ),
            SliverFillRemaining(
              hasScrollBody: false,
              fillOverscroll: false,
              child: HomeEmptyCategoryState(
                category: category,
                theme: theme,
                safeBottom: safeBottom,
                onCreateAlbum: () => _handleCreateAlbum(theme),
              ),
            ),
          ] else ...<Widget>[
            const SliverToBoxAdapter(child: SizedBox(height: 6)),
            if (capsule != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: buildCapsuleWidget(capsule),
                ),
              )
            else if (motionEntries.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: _HomeMotionMomentsEntryCard(
                    key: const Key('home_motion_moments_entry'),
                    motionEntries: motionEntries,
                    theme: theme,
                    screenWidth: screenWidth,
                    dpr: dpr,
                    onTap: _openMotionMoments,
                  ),
                ),
              ),
            if (featured != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                  child: Builder(
                    builder: (_) {
                      final featuredTheme = AdaptivePhotoTheme.fromAlbumWithPack(
                        featured,
                        themeId: _effectiveThemeId(store),
                        ambientTintEnabled: store.ambientTintEnabled,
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
            if (capsule != null && motionEntries.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                  child: _HomeMotionMomentsEntryCard(
                    key: const Key('home_motion_moments_entry'),
                    motionEntries: motionEntries,
                    theme: theme,
                    screenWidth: screenWidth,
                    dpr: dpr,
                    onTap: _openMotionMoments,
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
                      final albumTheme = AdaptivePhotoTheme.fromAlbumWithPack(
                        album,
                        themeId: _effectiveThemeId(store),
                        ambientTintEnabled: store.ambientTintEnabled,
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

/// 独立持有一份 [PageController] 与分类导航作用域的「相册」Tab 内容视图，
/// 避免 260ms `AnimatedSwitcher` 淡入淡出重叠期内出现重复 Key 或双 PageView 抢占同一控制器。
class _HomeAlbumsTabView extends StatefulWidget {
  const _HomeAlbumsTabView({
    required this.tabs,
    required this.selectedCategory,
    required this.categoryPageValue,
    required this.theme,
    required this.atmosphere,
    required this.coupleLabel,
    required this.togetherDays,
    required this.albumCount,
    required this.totalPhotoCount,
    required this.onSearchTap,
    required this.onAtmosphereTap,
    required this.onSettingsTap,
    required this.onCoupleProfileTap,
    required this.onSelectCategory,
    required this.onLongPressCategory,
    required this.onAddCategoryTap,
    required this.onPageCategoryChanged,
    required this.pageBuilder,
  });

  final List<String> tabs;
  final String selectedCategory;
  final ValueNotifier<double> categoryPageValue;
  final AdaptivePhotoTheme theme;
  final ThemeAtmosphere atmosphere;
  final String coupleLabel;
  final int? togetherDays;
  final int albumCount;
  final int totalPhotoCount;
  final VoidCallback onSearchTap;
  final VoidCallback onAtmosphereTap;
  final VoidCallback onSettingsTap;
  final VoidCallback onCoupleProfileTap;
  final ValueChanged<String> onSelectCategory;
  final ValueChanged<String> onLongPressCategory;
  final VoidCallback onAddCategoryTap;
  final ValueChanged<String> onPageCategoryChanged;
  final Widget Function(BuildContext context, String category) pageBuilder;

  @override
  State<_HomeAlbumsTabView> createState() => _HomeAlbumsTabViewState();
}

class _HomeAlbumsTabViewState extends State<_HomeAlbumsTabView> {
  late final PageController _pageCtrl;
  int? _programmaticTargetPage;
  int _programmaticEpoch = 0;

  @override
  void initState() {
    super.initState();
    final initial = widget.tabs
        .indexOf(widget.selectedCategory)
        .clamp(0, widget.tabs.isEmpty ? 0 : widget.tabs.length - 1);
    widget.categoryPageValue.value = initial.toDouble();
    _pageCtrl = PageController(initialPage: initial);
    _pageCtrl.addListener(_onPageScroll);
  }

  @override
  void didUpdateWidget(covariant _HomeAlbumsTabView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final tabsChanged = !listEquals(oldWidget.tabs, widget.tabs);
    final categoryChanged =
        oldWidget.selectedCategory != widget.selectedCategory;
    if (!tabsChanged && !categoryChanged) return;

    final expectedIdx = widget.tabs.indexOf(widget.selectedCategory);
    if (expectedIdx < 0) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageCtrl.hasClients) return;
      final currentPage = _pageCtrl.position.haveDimensions
          ? (_pageCtrl.page ?? expectedIdx.toDouble()).round()
          : -1;
      if (currentPage == expectedIdx) {
        _programmaticTargetPage = null;
        _programmaticEpoch += 1;
        return;
      }

      if (tabsChanged || AppMotion.reduceMotionOf(context)) {
        _programmaticTargetPage = null;
        _programmaticEpoch += 1;
        _pageCtrl.jumpToPage(expectedIdx);
        widget.categoryPageValue.value = expectedIdx.toDouble();
      } else {
        final int epoch = ++_programmaticEpoch;
        _programmaticTargetPage = expectedIdx;
        _pageCtrl
            .animateToPage(
              expectedIdx,
              duration: const Duration(milliseconds: 340),
              curve: Curves.easeOutCubic,
            )
            .whenComplete(() {
              if (mounted && _programmaticEpoch == epoch) {
                _programmaticTargetPage = null;
              }
            });
      }
    });
  }

  @override
  void dispose() {
    _programmaticTargetPage = null;
    _programmaticEpoch += 1;
    _pageCtrl
      ..removeListener(_onPageScroll)
      ..dispose();
    super.dispose();
  }

  void _onPageScroll() {
    if (!_pageCtrl.hasClients || !mounted) return;
    final page = _pageCtrl.page;
    if (page == null) return;
    if ((page - widget.categoryPageValue.value).abs() > 0.002) {
      widget.categoryPageValue.value = page;
    }
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = AppMotion.reduceMotionOf(context);
    return Column(
      key: const ValueKey<String>('home_albums_tab'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        HomeMagazineHeader(
          theme: widget.theme,
          atmosphere: widget.atmosphere,
          coupleLabel: widget.coupleLabel,
          togetherDays: widget.togetherDays,
          albumCount: widget.albumCount,
          totalPhotoCount: widget.totalPhotoCount,
          onSearchTap: widget.onSearchTap,
          onAtmosphereTap: widget.onAtmosphereTap,
          onSettingsTap: widget.onSettingsTap,
          onCoupleProfileTap: widget.onCoupleProfileTap,
        ),
        HomeCategoryTabBar(
          tabs: widget.tabs,
          categoryPageValue: widget.categoryPageValue,
          selectedCategory: widget.selectedCategory,
          theme: widget.theme,
          onSelectCategory: widget.onSelectCategory,
          onLongPressCategory: widget.onLongPressCategory,
          onAddCategoryTap: widget.onAddCategoryTap,
        ),
        const SizedBox(height: 6),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification.depth != 0) return false;
              if (notification is ScrollStartNotification &&
                  notification.dragDetails != null) {
                if (_programmaticTargetPage != null) {
                  _programmaticTargetPage = null;
                  _programmaticEpoch += 1;
                }
              } else if (notification is ScrollEndNotification &&
                  _programmaticTargetPage == null &&
                  _pageCtrl.hasClients &&
                  _pageCtrl.position.haveDimensions &&
                  widget.tabs.isNotEmpty) {
                final int settledIdx = (_pageCtrl.page ?? 0.0)
                    .round()
                    .clamp(0, widget.tabs.length - 1);
                final String settledCat = widget.tabs[settledIdx];
                if (widget.selectedCategory != settledCat) {
                  widget.onPageCategoryChanged(settledCat);
                }
              }
              return false;
            },
            child: PageView.builder(
              controller: _pageCtrl,
              physics: const BouncingScrollPhysics(),
              itemCount: widget.tabs.length,
              onPageChanged: (idx) {
                if (idx < 0 || idx >= widget.tabs.length) return;
                if (_programmaticTargetPage != null) {
                  if (idx != _programmaticTargetPage) {
                    return;
                  }
                  _programmaticTargetPage = null;
                }
                final cat = widget.tabs[idx];
                if (widget.selectedCategory != cat) {
                  V3HapticsBridge.trigger('glass_switch');
                  widget.onPageCategoryChanged(cat);
                }
              },
            itemBuilder: (context, index) {
              final category = widget.tabs[index];
              final pageChild = RepaintBoundary(
                key: ValueKey<String>('cat_page_$category'),
                child: widget.pageBuilder(context, category),
              );

              if (reduceMotion) {
                return pageChild;
              }

              return AnimatedBuilder(
                animation: _pageCtrl,
                builder: (context, child) {
                  final double current = (_pageCtrl.hasClients &&
                          _pageCtrl.position.haveDimensions)
                      ? (_pageCtrl.page ?? widget.categoryPageValue.value)
                      : widget.categoryPageValue.value;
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
        ),
      ],
    );
  }
}

/// 首页「全部」分类顶部的「动态瞬间」智能聚合轻入口卡（液态玻璃质感，仅在有动态照片时展现）。
class _HomeMotionMomentsEntryCard extends StatelessWidget {
  const _HomeMotionMomentsEntryCard({
    super.key,
    required this.motionEntries,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.onTap,
  });

  final List<LibraryPhotoEntry> motionEntries;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final count = motionEntries.length;
    final previews = motionEntries.take(3).toList(growable: false);
    const double thumbWidth = 30.0;
    const double thumbHeight = 36.0;
    const double overlapStep = 16.0;
    final double stackWidth =
        thumbWidth + (previews.length - 1) * overlapStep;

    return Semantics(
      button: true,
      label: '动态瞬间，$count 帧会动的回忆',
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 20,
        pressedScale: 0.985,
        rippleColor: theme.accent,
        child: LiquidGlassContainer(
          theme: theme,
          borderRadius: 20,
          blurSigma: 0,
          enableBlur: false,
          fillColor: theme.cardSurfaceBg,
          padding: const EdgeInsets.fromLTRB(13, 11, 12, 11),
          child: Row(
            children: <Widget>[
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.accent.withValues(
                    alpha: theme.isLight ? 0.14 : 0.22,
                  ),
                  border: Border.all(
                    color: theme.accent.withValues(alpha: 0.36),
                    width: 0.6,
                  ),
                ),
                child: Icon(
                  Icons.motion_photos_on_rounded,
                  size: 18,
                  color: theme.accent,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '动态瞬间',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.chapterQuoteStyle.copyWith(
                        fontSize: 15.5,
                        height: 1.25,
                        fontWeight: FontWeight.w500,
                        color: theme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$count 帧会动的回忆 · 实况与动图聚合',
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
              const SizedBox(width: 8),
              SizedBox(
                width: stackWidth,
                height: thumbHeight,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    for (int i = previews.length - 1; i >= 0; i--)
                      Positioned(
                        left: i * overlapStep,
                        top: 0,
                        width: thumbWidth,
                        height: thumbHeight,
                        child: Container(
                          padding: const EdgeInsets.all(1.5),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            color: theme.paperFrameBg,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: 0.6,
                            ),
                            boxShadow: <BoxShadow>[
                              BoxShadow(
                                color: Colors.black.withValues(
                                  alpha: theme.isLight ? 0.10 : 0.28,
                                ),
                                blurRadius: 4,
                                offset: const Offset(0, 1.5),
                              ),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(6.5),
                            child: Image(
                              image: PhotoImageProviders.stillForTier(
                                previews[i].photo.assetPath,
                                tier: PhotoDecodeTier.microGrid,
                                logicalScreenWidth: screenWidth * 0.2,
                                devicePixelRatio: dpr,
                                isAnimated: previews[i].photo.isAnimatedImage,
                              ),
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                              errorBuilder: (context, _, _) => ColoredBox(
                                color: theme.surfaceSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.accent.withValues(
                    alpha: theme.isLight ? 0.10 : 0.18,
                  ),
                ),
                child: Icon(
                  Icons.chevron_right_rounded,
                  size: 17,
                  color: theme.accent,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
