import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/motion_playback_preferences.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/album_action_sheets.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/gallery_photo_card.dart';
import '../widgets/glass_toast.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/photo_zoom_route.dart';
import '../widgets/silk_shader_canvas.dart';
import '../widgets/spring_pressable.dart';
import 'home/home_floating_dock.dart';
import 'memory_player_page.dart';
import 'photo_viewer_page.dart';

/// 「动态瞬间」聚合页子筛选维度。
enum MotionMomentsFilter {
  all('全部动态'),
  live('实况 LIVE'),
  animated('动图 GIF');

  const MotionMomentsFilter(this.label);
  final String label;
}

/// 首页智能入口进入的「动态瞬间」专属聚合页：
/// - 实时汇聚全库实况照片与多帧动图
/// - 支持「全部动态 / 实况 LIVE / 动图 GIF」筛选与 2/3 列网格切换
/// - 严格静帧网格渲染 + PhotoZoomRoute 零重影转场
/// - 支持多选批量整理、移入相册、删除及一键启动动态回忆剧场
class MotionMomentsPage extends StatefulWidget {
  const MotionMomentsPage({
    super.key,
    required this.libraryStore,
    required this.interactionStore,
    this.coupleSpaceStore,
  });

  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final CoupleSpaceStore? coupleSpaceStore;

  @override
  State<MotionMomentsPage> createState() => _MotionMomentsPageState();
}

class _MotionMomentsPageState extends State<MotionMomentsPage> {
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<String?> _hiddenSourcePhotoId =
      ValueNotifier<String?>(null);
  final Map<String, GlobalKey> _itemKeys = <String, GlobalKey>{};

  late Listenable _mergedListenable;

  MotionMomentsFilter _filter = MotionMomentsFilter.all;
  int _columnTierIndex = 1;
  bool _isSelecting = false;
  bool _batchBusy = false;
  final Set<String> _selectedCompositeKeys = <String>{};

  @override
  void initState() {
    super.initState();
    _mergedListenable = _createMergedListenable();
    unawaited(MotionPlaybackPreferences.instance.load());
  }

  @override
  void didUpdateWidget(covariant MotionMomentsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.libraryStore != widget.libraryStore ||
        oldWidget.interactionStore != widget.interactionStore) {
      _mergedListenable = _createMergedListenable();
    }
  }

  Listenable _createMergedListenable() => Listenable.merge(<Listenable>[
    widget.libraryStore,
    widget.interactionStore.totalExtraHeartsNotifier,
    MotionPlaybackPreferences.instance,
  ]);

  List<int> _columnOptionsForSpec(AppWindowSpec spec, double availW) {
    if (spec.isPhoneLayout && spec.isPortrait) {
      return const <int>[2, 3];
    }
    if (spec.useLeftNavRail) {
      final int mid = spec.gridColumnsForWidth(
        availW,
        targetTileWidth: 172.0,
        minCols: 4,
        maxCols: 6,
      );
      return <int>{
        math.max(3, mid - 2),
        mid,
        math.min(8, mid + 2),
      }.toList(growable: false)..sort();
    }
    final int base = spec.gridColumnsForWidth(
      availW,
      targetTileWidth: 164.0,
      minCols: 2,
      maxCols: 6,
    );
    return <int>{
      math.max(2, base - 1),
      base,
      math.min(6, base + 1),
    }.toList(growable: false)..sort();
  }

  int _effectiveColumnsForSpec(AppWindowSpec spec, double availW) {
    final options = _columnOptionsForSpec(spec, availW);
    return options[_columnTierIndex.clamp(0, options.length - 1)];
  }

  @override
  void dispose() {
    _itemKeys.clear();
    _scrollController.dispose();
    _hiddenSourcePhotoId.dispose();
    super.dispose();
  }

  void _pruneStaleItemKeys(List<LibraryPhotoEntry> activeEntries) {
    if (_itemKeys.isEmpty) return;
    final activeIds = <String>{
      for (final entry in activeEntries) entry.photo.id,
      if (_hiddenSourcePhotoId.value != null) _hiddenSourcePhotoId.value!,
    };
    _itemKeys.removeWhere((id, _) => !activeIds.contains(id));
  }

  String _compositeKey(LibraryPhotoEntry entry) =>
      '${entry.album.albumId}::${entry.photo.id}';

  GlobalKey _keyForPhoto(String photoId) =>
      _itemKeys.putIfAbsent(photoId, GlobalKey.new);

  Rect? _resolveSourceRect(String photoId) {
    final key = _itemKeys[photoId];
    final ctx = key?.currentContext;
    if (ctx == null) return null;
    final renderObj = ctx.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize) return null;
    final topLeft = renderObj.localToGlobal(Offset.zero);
    return topLeft & renderObj.size;
  }

  List<LibraryPhotoEntry> _filterEntries(List<LibraryPhotoEntry> allMotion) {
    switch (_filter) {
      case MotionMomentsFilter.all:
        return allMotion;
      case MotionMomentsFilter.live:
        return allMotion
            .where((entry) => entry.photo.isLivePhoto)
            .toList(growable: false);
      case MotionMomentsFilter.animated:
        return allMotion
            .where((entry) => entry.photo.isAnimatedImage)
            .toList(growable: false);
    }
  }

  List<({String dateLabel, List<LibraryPhotoEntry> entries})> _groupByDate(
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

  AdaptivePhotoTheme _resolveTheme(
    List<LibraryPhotoEntry> filteredEntries,
    List<LibraryPhotoEntry> allMotion,
  ) {
    final PhotoItem? photo = filteredEntries.isNotEmpty
        ? filteredEntries.first.photo
        : (allMotion.isNotEmpty ? allMotion.first.photo : null);
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: widget.libraryStore.effectiveGalleryTheme(),
      photo: photo,
      ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
    );
  }

  Future<void> _openViewer(
    List<LibraryPhotoEntry> entries,
    int index,
  ) async {
    if (entries.isEmpty || index < 0 || index >= entries.length) return;
    final spec = AppWindowSpec.of(context);
    final mediaPadding = MediaQuery.paddingOf(context);
    final screenWidth = spec.width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final double hPad = spec.isTabletDevice ? spec.horizontalPadding : 16.0;
    final double availW = math.max(
      120.0,
      screenWidth - mediaPadding.horizontal - hPad * 2,
    );
    final int effectiveColumns = _effectiveColumnsForSpec(spec, availW);
    final double cellWidth = math.max(
      48.0,
      (availW - 8.0 * (effectiveColumns - 1)) / effectiveColumns,
    );
    final tier = effectiveColumns <= 2
        ? PhotoDecodeTier.editorialCard
        : PhotoDecodeTier.microGrid;

    final thumbProviders = <String, ImageProvider>{};
    for (final entry in entries) {
      thumbProviders[entry.photo.id] = PhotoImageProviders.stillForTier(
        entry.photo.assetPath,
        tier: tier,
        logicalScreenWidth: cellWidth,
        devicePixelRatio: dpr,
        isAnimated: entry.photo.isAnimatedImage,
        sha256: entry.photo.sha256,
      );
    }

    final initial = entries[index].photo;
    final handle = PhotoZoomHandle(
      initialPhoto: initial,
      initialProvider: thumbProviders[initial.id]!,
      sourceRadius: 11.0,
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
            coupleSpaceStore: widget.coupleSpaceStore,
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

  Future<void> _playMotionTheater(
    List<LibraryPhotoEntry> entries,
    AdaptivePhotoTheme theme,
  ) async {
    if (entries.isEmpty) {
      GlassToast.show(
        context,
        '当前筛选下还没有可放映的动态照片',
        theme: theme,
        icon: Icons.motion_photos_on_rounded,
      );
      return;
    }
    final photos = entries.map((e) => e.photo).toList(growable: false);
    final firstPhoto = photos.first;
    final title = switch (_filter) {
      MotionMomentsFilter.all => '动态瞬间',
      MotionMomentsFilter.live => '实况瞬间',
      MotionMomentsFilter.animated => '动图瞬间',
    };
    final virtualAlbum = AlbumModel(
      albumId: 'motion_moments_virtual',
      title: title,
      date: firstPhoto.dateLabel,
      subtitle: '${photos.length} 帧会动的回忆',
      coupleLabel: widget.libraryStore.coupleLabel,
      coverPhotoId: firstPhoto.id,
      closingLine: '每一帧微风与心跳，都在此刻轻轻回放',
      photos: photos,
      category: '动态瞬间',
    );
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => MemoryPlayerPage(
          album: virtualAlbum,
          store: widget.interactionStore,
        ),
      ),
    );
  }

  Future<void> _batchEditSelected(
    List<LibraryPhotoEntry> currentEntries,
    Set<String> validKeys,
    AdaptivePhotoTheme theme,
  ) async {
    if (_batchBusy || validKeys.isEmpty) return;
    final selectedEntries = currentEntries
        .where((e) => validKeys.contains(_compositeKey(e)))
        .toList(growable: false);
    if (selectedEntries.isEmpty) return;

    setState(() => _batchBusy = true);
    try {
      final result = await showBatchEditPhotosMetaDialog(
        context,
        theme: theme,
        selectedCount: selectedEntries.length,
        initialDateLabel: selectedEntries.first.photo.dateLabel,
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
        _selectedCompositeKeys.clear();
        _isSelecting = false;
      });
      V3HapticsBridge.trigger('glass_switch');
      GlassToast.show(
        context,
        '已更新 $updated 张动态照片信息',
        theme: theme,
        icon: Icons.check_circle_outline_rounded,
      );
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '批量更新动态照片信息失败，请重试',
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _batchBusy = false);
      } else {
        _batchBusy = false;
      }
    }
  }

  Future<void> _moveSelected(
    List<LibraryPhotoEntry> currentEntries,
    Set<String> validKeys,
    AdaptivePhotoTheme theme,
  ) async {
    if (_batchBusy || validKeys.isEmpty) return;
    setState(() => _batchBusy = true);
    try {
      final targetAlbumId = await showMovePhotosSheet(
        context,
        libraryStore: widget.libraryStore,
        theme: theme,
      );
      if (targetAlbumId == null || !mounted) return;

      final groupedByFrom = <String, List<String>>{};
      for (final entry in currentEntries) {
        if (validKeys.contains(_compositeKey(entry)) &&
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
        _isSelecting = false;
      });
      if (groupedByFrom.isNotEmpty) {
        V3HapticsBridge.trigger('heart_bloom');
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '移动动态照片未能完成，请重试',
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _batchBusy = false);
      } else {
        _batchBusy = false;
      }
    }
  }

  Future<void> _deleteSelected(
    List<LibraryPhotoEntry> currentEntries,
    Set<String> validKeys,
    AdaptivePhotoTheme theme,
  ) async {
    if (_batchBusy || validKeys.isEmpty) return;
    final count = validKeys.length;
    setState(() => _batchBusy = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dCtx) => AlertDialog(
          backgroundColor: theme.surfaceSecondary,
          title: Text(
            '删除选中的 $count 张动态照片？',
            style: TextStyle(color: theme.textPrimary, fontSize: 17),
          ),
          content: Text(
            '删除后照片及伴生动态视频将从对应相册移除，无法撤销。',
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
              child: Text(
                '确认删除',
                style: TextStyle(color: theme.dangerColor),
              ),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;

      final groupedByFrom = <String, List<String>>{};
      for (final entry in currentEntries) {
        if (validKeys.contains(_compositeKey(entry))) {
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
          _isSelecting = false;
        });
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '删除动态照片未能完成，请重试',
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _batchBusy = false);
      } else {
        _batchBusy = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _mergedListenable,
      builder: (context, _) {
        final allMotion = widget.libraryStore.allMotionPhotoEntries();
        _pruneStaleItemKeys(allMotion);
        final liveCount = allMotion.where((e) => e.photo.isLivePhoto).length;
        final animatedCount =
            allMotion.where((e) => e.photo.isAnimatedImage).length;
        final filteredEntries = _filterEntries(allMotion);
        final groups = _groupByDate(filteredEntries);
        final theme = _resolveTheme(filteredEntries, allMotion);
        final spec = AppWindowSpec.of(context);
        final mediaPadding = MediaQuery.paddingOf(context);
        final safeBottom = mediaPadding.bottom;
        final safeLeft = mediaPadding.left;
        final safeRight = mediaPadding.right;
        final screenWidth = spec.width;
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final bool isTablet = spec.isTabletDevice;
        final double horizontalPadding = isTablet
            ? spec.horizontalPadding
            : 16.0;
        final double rawCrossWidth = math.max(
          120.0,
          screenWidth - safeLeft - safeRight,
        );
        final double stageWidth = spec.contentMaxWidth.isFinite
            ? math.min(rawCrossWidth, spec.contentMaxWidth)
            : rawCrossWidth;
        final double availW = math.max(
          120.0,
          stageWidth - horizontalPadding * 2,
        );
        final List<int> columnOptions = _columnOptionsForSpec(spec, availW);
        final int effectiveColumns = _effectiveColumnsForSpec(spec, availW);
        final double cellWidth = math.max(
          48.0,
          (availW - 8.0 * (effectiveColumns - 1)) / effectiveColumns,
        );
        final decodeTier = effectiveColumns <= 2
            ? PhotoDecodeTier.editorialCard
            : PhotoDecodeTier.microGrid;

        final indexMap = <String, int>{};
        final validFilterKeys = <String>{};
        for (var i = 0; i < filteredEntries.length; i++) {
          final key = _compositeKey(filteredEntries[i]);
          indexMap[key] = i;
          validFilterKeys.add(key);
        }
        final validSelectedKeys =
            _selectedCompositeKeys.intersection(validFilterKeys);
        final bool effectiveSelecting =
            _isSelecting && filteredEntries.isNotEmpty;
        if (_isSelecting && filteredEntries.isEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _isSelecting) {
              setState(() {
                _isSelecting = false;
                _selectedCompositeKeys.clear();
              });
            }
          });
        }

        return PopScope(
          canPop: !effectiveSelecting && !_batchBusy,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && !_batchBusy && _isSelecting) {
              setState(() {
                _isSelecting = false;
                _selectedCompositeKeys.clear();
              });
            }
          },
          child: AnnotatedRegion<SystemUiOverlayStyle>(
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
                    child: SilkShaderCanvas(
                      theme: theme,
                      animate: false,
                      tyndallIntensity: 0.42,
                    ),
                  ),
                ),
                SafeArea(
                  top: false,
                  bottom: false,
                  child: CustomScrollView(
                    key: const PageStorageKey<String>('motion_moments_scroll'),
                    controller: _scrollController,
                    physics: const BouncingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics(),
                    ),
                    slivers: <Widget>[
                      SliverToBoxAdapter(
                        child: SafeArea(
                          left: false,
                          right: false,
                          bottom: false,
                          child: AppResponsiveStage(
                            spec: spec,
                            horizontalPadding: horizontalPadding,
                            topPadding: spec.useLeftNavRail ? 6 : 10,
                            bottomPadding: spec.useLeftNavRail ? 6 : 8,
                            child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: <Widget>[
                                  GalleryBackButton(
                                    theme: theme,
                                    enabled: !_batchBusy,
                                    tooltip: effectiveSelecting
                                        ? '退出多选'
                                        : '返回上一页',
                                    onTap: () {
                                      if (_batchBusy) return;
                                      V3HapticsBridge.trigger('light_tap');
                                      if (_isSelecting) {
                                        setState(() {
                                          _isSelecting = false;
                                          _selectedCompositeKeys.clear();
                                        });
                                        return;
                                      }
                                      if (ModalRoute.of(context)?.isCurrent ==
                                          true) {
                                        Navigator.of(context).pop();
                                      }
                                    },
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        Text(
                                          '动态瞬间',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: ThemeTypography.titleStyle(
                                            fontSize: 23,
                                            height: 1.15,
                                            color: theme.textPrimary,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '共 ${allMotion.length} 帧 · 实况 $liveCount · 动图 $animatedCount',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: ThemeTypography.monoMetaStyle(
                                            fontSize: 11.5,
                                            color: theme.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (filteredEntries.isNotEmpty &&
                                      !_isSelecting) ...<Widget>[
                                    const SizedBox(width: 8),
                                    Flexible(
                                      flex: 0,
                                      child: Semantics(
                                        button: true,
                                        excludeSemantics: true,
                                        label: '播放动态剧场',
                                        child: SpringPressable(
                                          key: const Key(
                                            'motion_moments_play_theater',
                                          ),
                                          onTap: () => _playMotionTheater(
                                            filteredEntries,
                                            theme,
                                          ),
                                          borderRadius: 999,
                                          rippleColor: theme.accent,
                                          feedbackStyle:
                                              SpringFeedbackStyle.ritual,
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                              minHeight: 44.0,
                                            ),
                                            child: Center(
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 11,
                                                      vertical: 7,
                                                    ),
                                                decoration: BoxDecoration(
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                        999,
                                                      ),
                                                  color: theme.controlActiveBg,
                                                ),
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: <Widget>[
                                                    Icon(
                                                      Icons.play_arrow_rounded,
                                                      size: 15,
                                                      color:
                                                          theme.controlActiveFg,
                                                    ),
                                                    const SizedBox(width: 3),
                                                    Flexible(
                                                      child: Text(
                                                        '播放动态剧场',
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          fontSize: 12,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          color: theme
                                                              .controlActiveFg,
                                                        ),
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
                                ],
                              ),
                              if (liveCount > 0 && !_isSelecting)
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: TextButton.icon(
                                    key: const Key('motion_moments_live_mode'),
                                    style: TextButton.styleFrom(
                                      foregroundColor: theme.accent,
                                    ),
                                    onPressed: _batchBusy ? null : () {
                                      final prefs = MotionPlaybackPreferences.instance;
                                      unawaited(prefs.setLooping(!prefs.looping));
                                    },
                                    icon: Icon(MotionPlaybackPreferences.instance.looping
                                        ? Icons.repeat_rounded
                                        : Icons.play_arrow_rounded, size: 18),
                                    label: Text(MotionPlaybackPreferences.instance.looping
                                        ? '实况：柔滑循环'
                                        : '实况：单次原声'),
                                  ),
                                ),
                              const SizedBox(height: 12),
                              MediaQuery.withClampedTextScaling(
                                maxScaleFactor: 1.15,
                                child: Row(
                                  children: <Widget>[
                                    Expanded(
                                      child: SingleChildScrollView(
                                        scrollDirection: Axis.horizontal,
                                        physics: const BouncingScrollPhysics(),
                                        child: Row(
                                          children: MotionMomentsFilter.values
                                              .map((filter) {
                                                final active = _filter == filter;
                                                final count = switch (filter) {
                                                  MotionMomentsFilter.all =>
                                                    allMotion.length,
                                                  MotionMomentsFilter.live =>
                                                    liveCount,
                                                  MotionMomentsFilter.animated =>
                                                    animatedCount,
                                                };
                                                return Padding(
                                                  padding:
                                                      const EdgeInsets.only(
                                                        right: 7,
                                                      ),
                                                  child: Semantics(
                                                    button: true,
                                                    selected: active,
                                                    excludeSemantics: true,
                                                    label:
                                                        '${filter.label}，$count 张',
                                                    child: SpringPressable(
                                                      key: Key(
                                                        'motion_filter_${filter.name}',
                                                      ),
                                                      onTap: _batchBusy
                                                          ? null
                                                          : () {
                                                              if (_filter !=
                                                                  filter) {
                                                                V3HapticsBridge
                                                                    .trigger(
                                                                      'light_tap',
                                                                    );
                                                                setState(() {
                                                                  _filter =
                                                                      filter;
                                                                  _selectedCompositeKeys
                                                                      .clear();
                                                                });
                                                              }
                                                            },
                                                      borderRadius: 999,
                                                      rippleColor: theme.accent,
                                                      child: ConstrainedBox(
                                                        constraints:
                                                            const BoxConstraints(
                                                              minHeight: 44.0,
                                                            ),
                                                        child: Center(
                                                          child: AnimatedContainer(
                                                            duration: AppMotion
                                                                .reduceMotionOf(
                                                                  context,
                                                                )
                                                                ? Duration.zero
                                                                : AppMotion
                                                                      .quickSwitch,
                                                            curve: AppMotion
                                                                .switchCurve,
                                                            padding:
                                                                const EdgeInsets.symmetric(
                                                                  horizontal: 11,
                                                                  vertical: 6,
                                                                ),
                                                            decoration:
                                                                BoxDecoration(
                                                                  borderRadius:
                                                                      BorderRadius.circular(
                                                                        999,
                                                                      ),
                                                                  color: active
                                                                      ? theme
                                                                            .controlActiveBg
                                                                      : theme
                                                                            .cardSurfaceBg,
                                                                  border: Border.all(
                                                                    color: active
                                                                        ? theme
                                                                              .controlActiveBg
                                                                        : theme
                                                                              .cardBorderColor,
                                                                  ),
                                                                ),
                                                            child: Text(
                                                              '${filter.label} ($count)',
                                                              maxLines: 1,
                                                              softWrap: false,
                                                              style: TextStyle(
                                                                fontSize: 11.8,
                                                                fontWeight:
                                                                    active
                                                                    ? FontWeight
                                                                          .w600
                                                                    : FontWeight
                                                                          .w400,
                                                                color: active
                                                                    ? theme
                                                                          .controlActiveFg
                                                                    : theme
                                                                          .textPrimary,
                                                              ),
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                );
                                              })
                                              .toList(growable: false),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    LiquidGlassContainer(
                                      theme: theme,
                                      borderRadius: 999,
                                      blurSigma: 0,
                                      enableBlur: false,
                                      fillColor: theme.glassFillElevated,
                                      padding: const EdgeInsets.all(3),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: <Widget>[
                                          for (
                                            var idx = 0;
                                            idx < columnOptions.length;
                                            idx++
                                          )
                                            () {
                                              final int cols =
                                                  columnOptions[idx];
                                              final bool active =
                                                  effectiveColumns == cols;
                                              return Semantics(
                                                button: true,
                                                selected: active,
                                                excludeSemantics: true,
                                                label: '切换为 $cols 列网格',
                                                child: GestureDetector(
                                                  key: Key('motion_grid_$cols'),
                                                  behavior:
                                                      HitTestBehavior.opaque,
                                                  onTap: () {
                                                    if (effectiveColumns !=
                                                        cols) {
                                                      V3HapticsBridge.trigger(
                                                        'light_tap',
                                                      );
                                                      setState(
                                                        () => _columnTierIndex =
                                                            idx,
                                                      );
                                                    }
                                                  },
                                                  child: ConstrainedBox(
                                                    constraints:
                                                        const BoxConstraints(
                                                          minWidth: 38.0,
                                                          minHeight: 38.0,
                                                        ),
                                                    child: Center(
                                                      child: AnimatedContainer(
                                                        duration:
                                                            AppMotion
                                                                .reduceMotionOf(
                                                                  context,
                                                                )
                                                            ? Duration.zero
                                                            : AppMotion
                                                                  .quickSwitch,
                                                        curve: AppMotion
                                                            .switchCurve,
                                                        padding:
                                                            const EdgeInsets.symmetric(
                                                              horizontal: 8,
                                                              vertical: 4.5,
                                                            ),
                                                        decoration: BoxDecoration(
                                                          borderRadius:
                                                              BorderRadius.circular(
                                                                999,
                                                              ),
                                                          color: active
                                                              ? theme
                                                                    .controlActiveBg
                                                              : Colors
                                                                    .transparent,
                                                        ),
                                                        child: Text(
                                                          '$cols列',
                                                          maxLines: 1,
                                                          softWrap: false,
                                                          style: TextStyle(
                                                            fontSize: 11.2,
                                                            fontWeight: active
                                                                ? FontWeight
                                                                      .w600
                                                                : FontWeight
                                                                      .w400,
                                                            color: active
                                                                ? theme
                                                                      .controlActiveFg
                                                                : theme
                                                                      .textSecondary,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              );
                                            }(),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Semantics(
                                      button: true,
                                      enabled:
                                          !_batchBusy &&
                                          (_isSelecting ||
                                              filteredEntries.isNotEmpty),
                                      excludeSemantics: true,
                                      label: _isSelecting ? '完成选择' : '选择动态照片',
                                      child: Opacity(
                                        opacity:
                                            (_batchBusy ||
                                                (!_isSelecting &&
                                                    filteredEntries.isEmpty))
                                            ? 0.48
                                            : 1.0,
                                        child: SpringPressable(
                                          key: const Key(
                                            'motion_select_toggle',
                                          ),
                                          onTap:
                                              (_batchBusy ||
                                                  (!_isSelecting &&
                                                      filteredEntries.isEmpty))
                                              ? null
                                              : () {
                                                  V3HapticsBridge.trigger(
                                                    'light_tap',
                                                  );
                                                  setState(() {
                                                    _isSelecting =
                                                        !_isSelecting;
                                                    if (!_isSelecting) {
                                                      _selectedCompositeKeys
                                                          .clear();
                                                    }
                                                  });
                                                },
                                          borderRadius: 999,
                                          rippleColor: theme.accent,
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                              minWidth: 44.0,
                                              minHeight: 44.0,
                                            ),
                                            child: Center(
                                              child: LiquidGlassContainer(
                                                theme: theme,
                                                borderRadius: 999,
                                                blurSigma: 0,
                                                enableBlur: false,
                                                fillColor: _isSelecting
                                                    ? theme.controlActiveBg
                                                    : theme.glassFillElevated,
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 11,
                                                      vertical: 6.5,
                                                    ),
                                                child: Text(
                                                  _isSelecting ? '完成' : '选择',
                                                  maxLines: 1,
                                                  softWrap: false,
                                                  style:
                                                      ThemeTypography.metaStyle(
                                                        fontSize: 12,
                                                        fontWeight:
                                                            FontWeight.w500,
                                                        color: _isSelecting
                                                            ? theme
                                                                  .controlActiveFg
                                                            : theme.textPrimary,
                                                      ),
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
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (groups.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        fillOverscroll: false,
                        child: _buildEmptyState(
                          context,
                          allMotionEmpty: allMotion.isEmpty,
                          theme: theme,
                          spec: spec,
                          safeBottom: safeBottom,
                        ),
                      )
                    else ...<Widget>[
                      for (final group in groups) ...<Widget>[
                        buildResponsiveStageSliver(
                          spec: spec,
                          horizontalPadding: horizontalPadding,
                          topPadding: 14,
                          bottomPadding: 8,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Row(
                              children: <Widget>[
                                Flexible(
                                  child: Text(
                                    group.dateLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.sectionHeadingStyle(
                                      fontSize: 15,
                                      color: theme.textPrimary,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '${group.entries.length}张',
                                  maxLines: 1,
                                  softWrap: false,
                                  style: ThemeTypography.monoMetaStyle(
                                    fontSize: 11.5,
                                    color: theme.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        buildResponsiveStageSliverWrapper(
                          spec: spec,
                          horizontalPadding: horizontalPadding,
                          sliver: SliverGrid(
                            delegate: SliverChildBuilderDelegate(
                              (context, idx) {
                                final entry = group.entries[idx];
                                final cKey = _compositeKey(entry);
                                final selected =
                                    validSelectedKeys.contains(cKey);
                                final provider =
                                    PhotoImageProviders.stillForTier(
                                  entry.photo.assetPath,
                                  tier: decodeTier,
                                  logicalScreenWidth: cellWidth,
                                  devicePixelRatio: dpr,
                                  isAnimated: entry.photo.isAnimatedImage,
                                  sha256: entry.photo.sha256,
                                );
                                final totalHearts = widget.interactionStore
                                    .heartCountFor(entry.photo);
                                final hasWhisper = widget.interactionStore
                                    .whispersFor(entry.photo)
                                    .isNotEmpty;

                                return Stack(
                                  fit: StackFit.expand,
                                  children: <Widget>[
                                    GalleryPhotoCard(
                                      photo: entry.photo,
                                      provider: provider,
                                      theme: theme,
                                      lightweight: true,
                                      sourceKey: _keyForPhoto(entry.photo.id),
                                      hiddenPhotoIdListenable:
                                          _hiddenSourcePhotoId,
                                      borderRadius: 11,
                                      selectionMode: _isSelecting,
                                      isSelected: selected,
                                      onTap: () {
                                        if (_isSelecting) {
                                          V3HapticsBridge.trigger('light_tap');
                                          setState(() {
                                            if (selected) {
                                              _selectedCompositeKeys
                                                  .remove(cKey);
                                            } else {
                                              _selectedCompositeKeys.add(cKey);
                                            }
                                          });
                                        } else {
                                          final fullIdx = indexMap[cKey] ?? 0;
                                          _openViewer(filteredEntries, fullIdx);
                                        }
                                      },
                                      onLongPress: () {
                                        V3HapticsBridge.trigger('light_tap');
                                        setState(() {
                                          _isSelecting = true;
                                          _selectedCompositeKeys.add(cKey);
                                        });
                                      },
                                    ),
                                    if (!_isSelecting &&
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
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                              color: Colors.black.withValues(
                                                alpha: 0.48,
                                              ),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: <Widget>[
                                                if (hasWhisper)
                                                  const Icon(
                                                    Icons
                                                        .chat_bubble_outline_rounded,
                                                    size: 9.5,
                                                    color: Colors.white,
                                                  ),
                                                if (hasWhisper &&
                                                    totalHearts >= 2)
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
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: effectiveColumns,
                              crossAxisSpacing: 8,
                              mainAxisSpacing: 8,
                              childAspectRatio: 1.0,
                            ),
                          ),
                        ),
                      ],
                      SliverToBoxAdapter(
                        child: SizedBox(
                          height: safeBottom + (effectiveSelecting ? 104 : 40),
                        ),
                      ),
                    ],
                  ],
                ),
                ),
                if (effectiveSelecting)
                  Positioned(
                    left: safeLeft + 18,
                    right: safeRight + 18,
                    bottom: safeBottom + 14,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: (isTablet || spec.isPhoneLandscape)
                              ? 560.0
                              : double.infinity,
                        ),
                        child: RepaintBoundary(
                          child: HomeTimelineSelectionBar(
                            theme: theme,
                            selectedCount: validSelectedKeys.length,
                            onBatchEditPressed: () => _batchEditSelected(
                              filteredEntries,
                              validSelectedKeys,
                              theme,
                            ),
                            onMovePressed: () => _moveSelected(
                              filteredEntries,
                              validSelectedKeys,
                              theme,
                            ),
                            onDeletePressed: () => _deleteSelected(
                              filteredEntries,
                              validSelectedKeys,
                              theme,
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
        );
      },
    );
  }

  Widget _buildEmptyState(
    BuildContext context, {
    required bool allMotionEmpty,
    required AdaptivePhotoTheme theme,
    required AppWindowSpec spec,
    required double safeBottom,
  }) {
    final bool compactH = spec.isCompactHeight;
    final double bottomPad = compactH ? 16.0 : (safeBottom + 48.0);
    return Center(
      child: SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          32,
          compactH ? 8 : 16,
          32,
          bottomPad,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                _filter == MotionMomentsFilter.animated
                    ? Icons.gif_box_outlined
                    : Icons.motion_photos_on_rounded,
                size: compactH ? 34 : 44,
                color: theme.textSecondary.withValues(alpha: 0.6),
              ),
              SizedBox(height: compactH ? 8 : 12),
              Text(
                allMotionEmpty ? '暂无动态瞬间' : '暂无符合「${_filter.label}」的照片',
                textAlign: TextAlign.center,
                style: ThemeTypography.sectionHeadingStyle(
                  color: theme.textPrimary,
                ),
              ),
              SizedBox(height: compactH ? 4 : 6),
              Text(
                allMotionEmpty
                    ? '导入实况照片或动图后，会动的回忆会自动汇聚到这里'
                    : '可以切换其他动态类型，查看画廊中收录的动态瞬间',
                textAlign: TextAlign.center,
                style: ThemeTypography.editorialCaptionStyle(
                  fontSize: 12.5,
                  color: theme.textSecondary,
                ),
              ),
              SizedBox(height: compactH ? 12 : 18),
              SpringPressable(
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  if (allMotionEmpty) {
                    if (ModalRoute.of(context)?.isCurrent == true) {
                      Navigator.of(context).pop();
                    }
                  } else {
                    setState(() {
                      _filter = MotionMomentsFilter.all;
                      _selectedCompositeKeys.clear();
                    });
                  }
                },
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: compactH ? 8 : 10,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.controlActiveBg,
                  ),
                  child: Text(
                    allMotionEmpty ? '返回私人画廊' : '查看全部动态',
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
}
