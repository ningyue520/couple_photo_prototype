import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../data/love_bucket_list_catalog.dart';
import '../models/bucket_list_model.dart';
import '../models/vision_cluster_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/offline_vision_service.dart';
import '../services/rituals_store.dart';
import '../services/vault_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/bucket_photo_picker_sheet.dart';
import '../widgets/bucket_poster_export_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/spring_pressable.dart';
import 'photo_viewer_page.dart';
import 'time_frame_camera_page.dart';

/// 打开「恋爱 100 件小事」照片点亮成就墙独立二级页。
Future<void> openLoveBucketListPage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  required RitualsStore ritualsStore,
  OfflineVisionService? visionService,
}) {
  V3HapticsBridge.trigger('light_tap');
  return Navigator.of(context).push<void>(
    GalleryPageRoute<void>(
      builder: (_) => LoveBucketListPage(
        theme: theme,
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        ritualsStore: ritualsStore,
        visionService: visionService,
      ),
    ),
  );
}

/// 供看图页「更多 -> 点亮恋爱小事」使用的极速一键点亮面板。
Future<void> showBucketQuickLightSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required RitualsStore ritualsStore,
  required LibraryPhotoEntry entry,
}) async {
  V3HapticsBridge.trigger('light_tap');
  if (!ritualsStore.isLoaded) {
    await ritualsStore.load().catchError((Object _) {});
    if (!context.mounted) return;
  }
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: const Color(0x661C1917),
    builder: (sheetCtx) => _BucketQuickLightSheetBody(
      hostContext: context,
      theme: theme,
      libraryStore: libraryStore,
      ritualsStore: ritualsStore,
      entry: entry,
    ),
  );
}

enum _BucketStatusFilter { all, completed, pending }

enum _BucketPhotoVisualState {
  none,
  publicPhoto,
  deletedDegraded,
  vaultSealed,
}

class LoveBucketListPage extends StatefulWidget {
  const LoveBucketListPage({
    super.key,
    required this.theme,
    required this.libraryStore,
    required this.interactionStore,
    required this.ritualsStore,
    this.visionService,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final RitualsStore ritualsStore;
  final OfflineVisionService? visionService;

  @override
  State<LoveBucketListPage> createState() => _LoveBucketListPageState();
}

class _LoveBucketListPageState extends State<LoveBucketListPage> {
  BucketChapter? _selectedChapter;
  _BucketStatusFilter _statusFilter = _BucketStatusFilter.all;
  bool _showHiddenItems = false;
  final math.Random _random = math.Random();

  OfflineVisionService get _vision =>
      widget.visionService ?? OfflineVisionService.instance;

  @override
  void initState() {
    super.initState();
    if (!widget.ritualsStore.isLoaded) {
      unawaited(widget.ritualsStore.load().catchError((Object _) {}));
    }
  }

  static bool _isVaultLikePath(String? path) {
    if (path == null) return false;
    final lower = path.trim().replaceAll('\\', '/').toLowerCase();
    return lower.contains('/private_vault/') ||
        lower.contains('/vault_media/') ||
        lower.contains('/vault_thumbs/') ||
        lower.endsWith('.wyv');
  }

  static bool _isVaultLikeAlbumId(String? albumId) {
    if (albumId == null) return false;
    final lower = albumId.trim().toLowerCase();
    return lower == '__vault__' ||
        lower.startsWith('vault_') ||
        lower.contains('private_vault');
  }

  ({
    _BucketPhotoVisualState state,
    LibraryPhotoEntry? entry,
  }) _resolvePhotoState(
    BucketCompletionRecord rec,
    Map<String, LibraryPhotoEntry> publicById,
    VaultStore? vaultStore,
  ) {
    final pid = rec.photoId?.trim();
    final isVaultRecord =
        _isVaultLikePath(rec.photoPathSnapshot) ||
        _isVaultLikeAlbumId(rec.albumId) ||
        (pid != null &&
            pid.isNotEmpty &&
            vaultStore != null &&
            vaultStore.items.any(
              (v) => v.id == pid,
            ));
    if (isVaultRecord) {
      return (state: _BucketPhotoVisualState.vaultSealed, entry: null);
    }
    if (pid != null && pid.isNotEmpty) {
      final matched = publicById[pid];
      if (matched != null && !_isVaultLikePath(matched.photo.assetPath)) {
        return (state: _BucketPhotoVisualState.publicPhoto, entry: matched);
      }
      return (state: _BucketPhotoVisualState.deletedDegraded, entry: null);
    }
    if (rec.hasPhotoReference) {
      return (state: _BucketPhotoVisualState.deletedDegraded, entry: null);
    }
    return (state: _BucketPhotoVisualState.none, entry: null);
  }

  static String _formatCompletedDate(int ms) {
    if (ms <= 0 || ms > 4102444800000) return '已点亮';
    try {
      final dt = DateTime.fromMillisecondsSinceEpoch(ms);
      return '${dt.year}.${dt.month.toString().padLeft(2, '0')}.${dt.day.toString().padLeft(2, '0')}';
    } catch (_) {
      return '已点亮';
    }
  }

  Future<void> _openLightUpFlow(
    BucketListItemDef item, {
    BucketCompletionRecord? existing,
  }) async {
    final selection = await showBucketPhotoPickerSheet(
      context,
      theme: widget.theme,
      libraryStore: widget.libraryStore,
      item: item,
      initialNote: existing?.note ?? '',
      initialPhotoId: existing?.photoId,
      visionService: _vision,
    );
    if (!mounted || selection == null) return;
    if (selection.openTimeFrameCamera) {
      final albumId = widget.libraryStore.albums.firstOrNull?.albumId;
      await openTimeFrameCameraPage(
        context,
        theme: widget.theme,
        libraryStore: widget.libraryStore,
        initialTargetAlbumId: albumId,
      );
      return;
    }

    await widget.ritualsStore.completeBucketItem(
      itemId: item.id,
      photoId: selection.entry?.photo.id,
      albumId: selection.entry?.album.albumId,
      photoPathSnapshot: selection.entry?.photo.assetPath,
      note: selection.note,
      completedAtMs: existing?.completedAtMs,
    );
    if (!mounted) return;
    GlassToast.show(
      context,
      existing == null ? '已点亮「${item.title}」' : '已更新「${item.title}」',
      theme: widget.theme,
      icon: Icons.auto_awesome_rounded,
    );
  }

  Future<void> _openCompletedDetailSheet(
    BucketListItemDef item,
    BucketCompletionRecord rec,
    _BucketPhotoVisualState photoState,
    LibraryPhotoEntry? entry,
  ) async {
    V3HapticsBridge.trigger('light_tap');
    final theme = widget.theme;
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0x661C1917),
      builder: (sheetCtx) {
        final maxH = (MediaQuery.sizeOf(sheetCtx).height * 0.78).clamp(
          260.0,
          560.0,
        );
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxH),
              child: Container(
                key: const Key('bucket_item_detail_sheet'),
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
                decoration: BoxDecoration(
                  color: theme.paperFrameBg,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: theme.cardBorderColor,
                    width: theme.cardBorderWidth,
                  ),
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Text(
                              item.codeLabel,
                              style: ThemeTypography.metaStyle(
                                color: theme.accent,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ).copyWith(
                                fontFeatures: ThemeTypography.tabularFigures,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                item.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.sectionHeadingStyle(
                                  color: theme.textPrimary,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '点亮于 ${_formatCompletedDate(rec.completedAtMs)}',
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 11.8,
                          ).copyWith(
                            fontFeatures: ThemeTypography.tabularFigures,
                          ),
                        ),
                        if (rec.note.trim().isNotEmpty) ...<Widget>[
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              color: theme.cardSurfaceBg,
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: theme.cardBorderWidth,
                              ),
                            ),
                            child: Text(
                              rec.note.trim(),
                              style: AppTheme.bodyStyle.copyWith(
                                color: theme.textPrimary,
                                fontSize: 13.5,
                                height: 1.5,
                              ),
                            ),
                          ),
                        ],
                        if (photoState ==
                            _BucketPhotoVisualState.deletedDegraded) ...<Widget>[
                          const SizedBox(height: 10),
                          Text(
                            '原绑定照片已移除 · 已纪念，待补选照片',
                            style: ThemeTypography.metaStyle(
                              color: theme.accent,
                              fontSize: 12,
                            ),
                          ),
                        ] else if (photoState ==
                            _BucketPhotoVisualState.vaultSealed) ...<Widget>[
                          const SizedBox(height: 10),
                          Text(
                            '已点亮 · 暗室珍藏（出于隐私保护不直接展示缩略图）',
                            style: ThemeTypography.metaStyle(
                              color: theme.accent,
                              fontSize: 12,
                            ),
                          ),
                        ],
                        const SizedBox(height: 14),
                        if (photoState == _BucketPhotoVisualState.publicPhoto &&
                            entry != null)
                          ListTile(
                            key: const Key('bucket_detail_view_photo_btn'),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              Icons.photo_outlined,
                              color: theme.accent,
                            ),
                            title: Text(
                              '查看点亮照片',
                              style: TextStyle(color: theme.textPrimary),
                            ),
                            onTap: () => Navigator.of(sheetCtx).pop('view'),
                          ),
                        ListTile(
                          key: const Key('bucket_detail_change_photo_btn'),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.edit_outlined,
                            color: theme.accent,
                          ),
                          title: Text(
                            photoState ==
                                    _BucketPhotoVisualState.deletedDegraded
                                ? '补选照片与修改随笔'
                                : '更换照片或编辑随笔',
                            style: TextStyle(color: theme.textPrimary),
                          ),
                          onTap: () => Navigator.of(sheetCtx).pop('edit'),
                        ),
                        ListTile(
                          key: const Key('bucket_detail_uncomplete_btn'),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.restart_alt_rounded,
                            color: theme.dangerColor,
                          ),
                          title: Text(
                            '取消点亮',
                            style: TextStyle(color: theme.dangerColor),
                          ),
                          onTap: () => Navigator.of(sheetCtx).pop('uncomplete'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );

    if (!mounted || action == null) return;
    if (action == 'view' && entry != null) {
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          builder: (_) => PhotoViewerPage(
            entries: <LibraryPhotoEntry>[entry],
            initialIndex: 0,
            interactionStore: widget.interactionStore,
            libraryStore: widget.libraryStore,
            thumbnailProviders: const <String, ImageProvider>{},
          ),
        ),
      );
    } else if (action == 'edit') {
      await _openLightUpFlow(item, existing: rec);
    } else if (action == 'uncomplete') {
      await widget.ritualsStore.uncompleteBucketItem(item.id);
      if (mounted) {
        GlassToast.show(
          context,
          '已取消点亮「${item.title}」',
          theme: widget.theme,
          icon: Icons.info_outline_rounded,
        );
      }
    }
  }

  Future<void> _openInspirationDrawDialog() async {
    V3HapticsBridge.trigger('light_tap');
    final state = widget.ritualsStore.bucketList;
    final pending = LoveBucketCatalog.mergedItems(state)
        .where((item) => !state.isCompleted(item.id))
        .toList(growable: false);
    if (pending.isEmpty) {
      GlassToast.show(
        context,
        '全部恋爱小事都已点亮！可以新增自定义小事继续打卡',
        theme: widget.theme,
        icon: Icons.auto_awesome_rounded,
      );
      return;
    }

    var picked = pending[_random.nextInt(pending.length)];
    final chosen = await showDialog<BucketListItemDef>(
      context: context,
      builder: (dCtx) {
        final theme = widget.theme;
        return StatefulBuilder(
          builder: (dCtx, setDialogState) {
            return AlertDialog(
              key: const Key('bucket_inspiration_draw_dialog'),
              backgroundColor: theme.paperFrameBg,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(24),
                side: BorderSide(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              title: Row(
                children: <Widget>[
                  Icon(Icons.auto_awesome_outlined, size: 18, color: theme.accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '今日灵感抽签',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: theme.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(6),
                      color: theme.accent.withValues(
                        alpha: theme.isLight ? 0.12 : 0.22,
                      ),
                    ),
                    child: Text(
                      '${picked.codeLabel} · ${picked.chapter.label}',
                      style: ThemeTypography.metaStyle(
                        color: theme.accent,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    picked.title,
                    style: AppTheme.albumTitleStyle.copyWith(
                      fontSize: 19,
                      color: theme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    picked.subtitle,
                    style: AppTheme.bodyStyle.copyWith(
                      fontSize: 13.2,
                      height: 1.45,
                      color: theme.textSecondary,
                    ),
                  ),
                ],
              ),
              actions: <Widget>[
                if (pending.length > 1)
                  TextButton(
                    key: const Key('bucket_draw_reroll_btn'),
                    onPressed: () {
                      V3HapticsBridge.trigger('light_tap');
                      setDialogState(() {
                        BucketListItemDef next = picked;
                        for (var tries = 0; tries < 5; tries++) {
                          final cand = pending[_random.nextInt(pending.length)];
                          if (cand.id != picked.id) {
                            next = cand;
                            break;
                          }
                        }
                        picked = next;
                      });
                    },
                    child: Text(
                      '换一条',
                      style: TextStyle(color: theme.textSecondary),
                    ),
                  ),
                TextButton(
                  key: const Key('bucket_draw_light_now_btn'),
                  onPressed: () => Navigator.of(dCtx).pop(picked),
                  child: Text(
                    '立刻去点亮',
                    style: TextStyle(
                      color: theme.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
    );

    if (!mounted || chosen == null) return;
    await _openLightUpFlow(chosen);
  }

  Future<void> _openCustomItemEditor({CustomBucketItem? editing}) async {
    V3HapticsBridge.trigger('light_tap');
    final result = await showDialog<
      ({String title, String subtitle, BucketChapter chapter})
    >(
      context: context,
      builder: (dCtx) => _CustomBucketItemDialog(
        theme: widget.theme,
        editing: editing,
      ),
    );
    if (!mounted || result == null || result.title.isEmpty) return;
    if (editing == null) {
      await widget.ritualsStore.addCustomBucketItem(
        title: result.title,
        subtitle: result.subtitle,
        chapter: result.chapter,
      );
      if (mounted) {
        GlassToast.show(
          context,
          '已新增「${result.title}」',
          theme: widget.theme,
          icon: Icons.check_circle_outline_rounded,
        );
      }
    } else {
      await widget.ritualsStore.updateCustomBucketItem(
        editing.id,
        title: result.title,
        subtitle: result.subtitle,
        chapter: result.chapter,
      );
      if (mounted) {
        GlassToast.show(
          context,
          '已更新「${result.title}」',
          theme: widget.theme,
          icon: Icons.check_circle_outline_rounded,
        );
      }
    }
  }

  Future<void> _openItemOptionsSheet(BucketListItemDef item) async {
    V3HapticsBridge.trigger('light_tap');
    final theme = widget.theme;
    final state = widget.ritualsStore.bucketList;
    final isHidden = state.isHidden(item.id);
    CustomBucketItem? customMatch;
    if (item.isCustom) {
      for (final c in state.customItems) {
        if (c.id == item.id) {
          customMatch = c;
          break;
        }
      }
    }

    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0x661C1917),
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                color: theme.paperFrameBg,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (customMatch != null) ...<Widget>[
                      ListTile(
                        key: const Key('bucket_opt_edit_custom'),
                        leading: Icon(Icons.edit_outlined, color: theme.accent),
                        title: Text(
                          '编辑自定义小事',
                          style: TextStyle(color: theme.textPrimary),
                        ),
                        onTap: () => Navigator.of(sheetCtx).pop('edit_custom'),
                      ),
                      ListTile(
                        key: const Key('bucket_opt_delete_custom'),
                        leading: Icon(
                          Icons.delete_outline_rounded,
                          color: theme.dangerColor,
                        ),
                        title: Text(
                          '删除自定义小事',
                          style: TextStyle(color: theme.dangerColor),
                        ),
                        onTap: () =>
                            Navigator.of(sheetCtx).pop('delete_custom'),
                      ),
                    ] else
                      ListTile(
                        key: const Key('bucket_opt_toggle_hide'),
                        leading: Icon(
                          isHidden
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          color: theme.accent,
                        ),
                        title: Text(
                          isHidden ? '恢复显示此条小事' : '隐藏此条小事',
                          style: TextStyle(color: theme.textPrimary),
                        ),
                        onTap: () => Navigator.of(sheetCtx).pop('toggle_hide'),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );

    if (!mounted || action == null) return;
    if (action == 'edit_custom' && customMatch != null) {
      await _openCustomItemEditor(editing: customMatch);
    } else if (action == 'delete_custom' && customMatch != null) {
      await widget.ritualsStore.removeCustomBucketItem(customMatch.id);
      if (mounted) {
        GlassToast.show(
          context,
          '已删除「${customMatch.title}」',
          theme: widget.theme,
          icon: Icons.delete_outline_rounded,
        );
      }
    } else if (action == 'toggle_hide') {
      await widget.ritualsStore.toggleHideBucketItem(item.id);
      if (mounted) {
        GlassToast.show(
          context,
          isHidden ? '已恢复显示「${item.title}」' : '已隐藏「${item.title}」',
          theme: widget.theme,
          icon: Icons.check_circle_outline_rounded,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final vaultStore = VaultScope.maybeOf(context);
    final listenables = <Listenable>[
      widget.ritualsStore,
      widget.libraryStore,
      ?vaultStore,
    ];

    return AnimatedBuilder(
      animation: Listenable.merge(listenables),
      builder: (context, _) {
        final media = MediaQuery.of(context);
        final screenWidth = media.size.width;
        final dpr = media.devicePixelRatio;
        final bool compact = screenWidth <= 345;
        final double hPad = compact ? 14.0 : 18.0;
        final state = widget.ritualsStore.bucketList;

        final publicById = <String, LibraryPhotoEntry>{
          for (final entry in widget.libraryStore.allPhotoEntries())
            entry.photo.id: entry,
        };

        final allVisible = LoveBucketCatalog.mergedItems(state);
        final totalCount = allVisible.length;
        final completedTotal = allVisible
            .where((item) => state.isCompleted(item.id))
            .length;
        final progressRatio = totalCount <= 0
            ? 0.0
            : (completedTotal / totalCount).clamp(0.0, 1.0);

        final chapterItems = LoveBucketCatalog.mergedItems(
          state,
          chapter: _selectedChapter,
          includeHidden: _showHiddenItems,
        );
        final filteredItems = chapterItems.where((item) {
          final done = state.isCompleted(item.id);
          return switch (_statusFilter) {
            _BucketStatusFilter.all => true,
            _BucketStatusFilter.completed => done,
            _BucketStatusFilter.pending => !done,
          };
        }).toList(growable: false);

        return Scaffold(
          key: const Key('love_bucket_list_page'),
          backgroundColor: theme.canvasBase,
          body: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // 顶部极净导航栏
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 8),
                  child: Row(
                    children: <Widget>[
                      SpringPressable(
                        key: const Key('bucket_back_btn'),
                        onTap: () => Navigator.of(context).pop(),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: theme.cardSurfaceBg,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Icon(
                            Icons.arrow_back_ios_new_rounded,
                            size: 16,
                            color: theme.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '恋爱 100 件小事',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.sectionHeadingStyle(
                            color: theme.textPrimary,
                            fontSize: 17.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      SpringPressable(
                        key: const Key('bucket_add_custom_btn'),
                        onTap: () => _openCustomItemEditor(),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 9 : 11,
                            vertical: 6.5,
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
                                Icons.add_rounded,
                                size: 15,
                                color: theme.accent,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                '自定义',
                                style: ThemeTypography.metaStyle(
                                  color: theme.textPrimary,
                                  fontSize: 11.6,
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

                Expanded(
                  child: CustomScrollView(
                    physics: const BouncingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics(),
                    ),
                    slivers: <Widget>[
                      // 顶部进度与灵感抽签/战报卡
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 12),
                          child: Container(
                            key: const Key('bucket_progress_card'),
                            padding: const EdgeInsets.fromLTRB(16, 15, 16, 14),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(
                                theme.cardRadius,
                              ),
                              color: theme.paperFrameBg,
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: theme.cardBorderWidth,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: <Widget>[
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: <Widget>[
                                          Text(
                                            '已点亮 $completedTotal / $totalCount',
                                            key: const Key(
                                              'bucket_progress_count_label',
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: ThemeTypography.titleStyle(
                                              color: theme.textPrimary,
                                              fontSize: compact ? 20 : 22,
                                            ).copyWith(
                                              fontFeatures: ThemeTypography
                                                  .tabularFigures,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            '每点亮一件，都是并肩走过的证据',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: ThemeTypography.metaStyle(
                                              color: theme.textSecondary,
                                              fontSize: 11.4,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    SpringPressable(
                                      key: const Key(
                                        'bucket_export_poster_btn',
                                      ),
                                      onTap: () => showBucketPosterExportSheet(
                                        context,
                                        theme: theme,
                                        libraryStore: widget.libraryStore,
                                        ritualsStore: widget.ritualsStore,
                                      ),
                                      borderRadius: 999,
                                      rippleColor: theme.accent,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 6.5,
                                        ),
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(999),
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
                                              Icons.ios_share_rounded,
                                              size: 13.5,
                                              color: theme.accent,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              '战报',
                                              style: ThemeTypography.metaStyle(
                                                color: theme.textPrimary,
                                                fontSize: 11.4,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 11),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(99),
                                  child: Container(
                                    height: 6,
                                    color: theme.surfaceSecondary,
                                    alignment: Alignment.centerLeft,
                                    child: AnimatedFractionallySizedBox(
                                      duration: AppMotion.reduceMotionOf(context)
                                          ? Duration.zero
                                          : const Duration(milliseconds: 280),
                                      curve: Curves.easeOutCubic,
                                      widthFactor: progressRatio,
                                      child: Container(color: theme.accent),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 11),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: <Widget>[
                                    SpringPressable(
                                      key: const Key(
                                        'bucket_inspiration_draw_btn',
                                      ),
                                      onTap: _openInspirationDrawDialog,
                                      borderRadius: 999,
                                      rippleColor: theme.accent,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 11,
                                          vertical: 6,
                                        ),
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          color: theme.accent.withValues(
                                            alpha: theme.isLight ? 0.12 : 0.22,
                                          ),
                                          border: Border.all(
                                            color: theme.accent.withValues(
                                              alpha: 0.35,
                                            ),
                                            width: theme.cardBorderWidth,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            Icon(
                                              Icons.auto_awesome_outlined,
                                              size: 14,
                                              color: theme.accent,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              '今日灵感抽签',
                                              style: ThemeTypography.metaStyle(
                                                color: theme.accent,
                                                fontSize: 11.6,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    for (final f in _BucketStatusFilter.values)
                                      _buildStatusPill(f, theme),
                                    if (state.hiddenIds.isNotEmpty)
                                      GestureDetector(
                                        key: const Key(
                                          'bucket_toggle_hidden_btn',
                                        ),
                                        onTap: () => setState(
                                          () => _showHiddenItems =
                                              !_showHiddenItems,
                                        ),
                                        child: Text(
                                          _showHiddenItems
                                              ? '收起已隐藏'
                                              : '已隐藏(${state.hiddenIds.length})',
                                          style: ThemeTypography.metaStyle(
                                            color: theme.textSecondary,
                                            fontSize: 11.2,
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

                      // 五大篇章横滑切换胶囊
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: SizedBox(
                            height: 34,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              physics: const BouncingScrollPhysics(),
                              padding: EdgeInsets.symmetric(horizontal: hPad),
                              children: <Widget>[
                                _buildChapterChip(null, '全部篇章', theme),
                                for (final ch in BucketChapter.values) ...<Widget>[
                                  const SizedBox(width: 8),
                                  _buildChapterChip(ch, ch.label, theme),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),

                      // 卡片成就墙
                      if (filteredItems.isEmpty)
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text(
                                '当前筛选下暂无条目',
                                style: ThemeTypography.metaStyle(
                                  color: theme.textSecondary,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ),
                        )
                      else
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 24),
                          sliver: SliverGrid.builder(
                            itemCount: filteredItems.length,
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 2,
                              crossAxisSpacing: 10,
                              mainAxisSpacing: 10,
                              childAspectRatio: compact ? 0.72 : 0.78,
                            ),
                            itemBuilder: (context, index) {
                              final item = filteredItems[index];
                              final rec = state.completionOf(item.id);
                              final isHidden = state.isHidden(item.id);
                              final resolved = rec == null
                                  ? (
                                      state: _BucketPhotoVisualState.none,
                                      entry: null,
                                    )
                                  : _resolvePhotoState(
                                      rec,
                                      publicById,
                                      vaultStore,
                                    );
                              return _BucketAchievementCard(
                                key: ValueKey<String>('bucket_card_${item.id}'),
                                item: item,
                                record: rec,
                                isHidden: isHidden,
                                photoState: resolved.state,
                                photoEntry: resolved.entry,
                                theme: theme,
                                screenWidth: screenWidth,
                                dpr: dpr,
                                onTap: () {
                                  if (rec == null) {
                                    _openLightUpFlow(item);
                                  } else {
                                    _openCompletedDetailSheet(
                                      item,
                                      rec,
                                      resolved.state,
                                      resolved.entry,
                                    );
                                  }
                                },
                                onLongPress: () => _openItemOptionsSheet(item),
                              );
                            },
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

  Widget _buildChapterChip(
    BucketChapter? chapter,
    String label,
    AdaptivePhotoTheme theme,
  ) {
    final active = _selectedChapter == chapter;
    return SpringPressable(
      key: ValueKey<String>(
        'bucket_chapter_${chapter?.storageKey ?? 'all'}',
      ),
      onTap: () {
        V3HapticsBridge.trigger('light_tap');
        setState(() => _selectedChapter = chapter);
      },
      borderRadius: 999,
      rippleColor: theme.accent,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: active ? theme.controlActiveBg : theme.cardSurfaceBg,
          border: Border.all(
            color: active ? theme.controlActiveBg : theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: Text(
          label,
          style: ThemeTypography.metaStyle(
            color: active ? theme.controlActiveFg : theme.textPrimary,
            fontSize: 11.8,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _buildStatusPill(
    _BucketStatusFilter filter,
    AdaptivePhotoTheme theme,
  ) {
    final active = _statusFilter == filter;
    final label = switch (filter) {
      _BucketStatusFilter.all => '全部',
      _BucketStatusFilter.completed => '已点亮',
      _BucketStatusFilter.pending => '待打卡',
    };
    return GestureDetector(
      key: ValueKey<String>('bucket_status_${filter.name}'),
      onTap: () {
        V3HapticsBridge.trigger('light_tap');
        setState(() => _statusFilter = filter);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: active ? theme.controlActiveBg : theme.surfaceSecondary,
        ),
        child: Text(
          label,
          style: ThemeTypography.metaStyle(
            color: active ? theme.controlActiveFg : theme.textSecondary,
            fontSize: 11,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

class _CustomBucketItemDialog extends StatefulWidget {
  const _CustomBucketItemDialog({
    required this.theme,
    this.editing,
  });

  final AdaptivePhotoTheme theme;
  final CustomBucketItem? editing;

  @override
  State<_CustomBucketItemDialog> createState() =>
      _CustomBucketItemDialogState();
}

class _CustomBucketItemDialogState extends State<_CustomBucketItemDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _subCtrl;
  late BucketChapter _selectedChapter;

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: widget.editing?.title ?? '');
    _subCtrl = TextEditingController(text: widget.editing?.subtitle ?? '');
    _selectedChapter = widget.editing?.chapter ?? BucketChapter.milestones;
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _subCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    return AlertDialog(
      key: const Key('bucket_custom_editor_dialog'),
      backgroundColor: theme.paperFrameBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      title: Text(
        widget.editing == null ? '新增自定义小事' : '编辑自定义小事',
        style: ThemeTypography.sectionHeadingStyle(
          color: theme.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TextField(
              key: const Key('bucket_custom_title_input'),
              controller: _titleCtrl,
              maxLength: 32,
              style: TextStyle(color: theme.textPrimary, fontSize: 14),
              decoration: InputDecoration(
                labelText: '小事标题',
                labelStyle: TextStyle(color: theme.textSecondary),
                hintText: '例如：一起去冰岛追极光',
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              key: const Key('bucket_custom_subtitle_input'),
              controller: _subCtrl,
              maxLength: 50,
              style: TextStyle(color: theme.textPrimary, fontSize: 13.5),
              decoration: InputDecoration(
                labelText: '心愿副标（选填）',
                labelStyle: TextStyle(color: theme.textSecondary),
                hintText: '写一句只属于你们的期待',
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: BucketChapter.values.map((ch) {
                final active = _selectedChapter == ch;
                return GestureDetector(
                  onTap: () => setState(() => _selectedChapter = ch),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: active
                          ? theme.controlActiveBg
                          : theme.surfaceSecondary,
                    ),
                    child: Text(
                      ch.label,
                      style: ThemeTypography.metaStyle(
                        color: active
                            ? theme.controlActiveFg
                            : theme.textPrimary,
                        fontSize: 11.2,
                      ),
                    ),
                  ),
                );
              }).toList(growable: false),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(
            '取消',
            style: TextStyle(color: theme.textSecondary),
          ),
        ),
        TextButton(
          key: const Key('bucket_custom_save_btn'),
          onPressed: () {
            final clean = _titleCtrl.text.trim();
            if (clean.isEmpty) return;
            Navigator.of(context).pop((
              title: clean,
              subtitle: _subCtrl.text.trim(),
              chapter: _selectedChapter,
            ));
          },
          child: Text(
            '保存',
            style: TextStyle(
              color: theme.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _BucketAchievementCard extends StatelessWidget {
  const _BucketAchievementCard({
    super.key,
    required this.item,
    required this.record,
    required this.isHidden,
    required this.photoState,
    required this.photoEntry,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.onTap,
    required this.onLongPress,
  });

  final BucketListItemDef item;
  final BucketCompletionRecord? record;
  final bool isHidden;
  final _BucketPhotoVisualState photoState;
  final LibraryPhotoEntry? photoEntry;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final completed = record != null;

    return GestureDetector(
      onLongPress: onLongPress,
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 16,
        pressedScale: 0.975,
        rippleColor: theme.accent,
        child: Opacity(
          opacity: isHidden ? 0.55 : 1.0,
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              color: completed ? theme.paperFrameBg : theme.cardSurfaceBg,
              border: Border.all(
                color: completed
                    ? theme.accent.withValues(alpha: 0.42)
                    : theme.cardBorderColor,
                width: completed ? 0.9 : theme.cardBorderWidth,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Text(
                      item.codeLabel,
                      style: ThemeTypography.metaStyle(
                        color: completed ? theme.accent : theme.textSecondary,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                    const Spacer(),
                    Icon(
                      completed
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      size: 15,
                      color: completed
                          ? theme.accent
                          : theme.textSecondary.withValues(alpha: 0.45),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: _buildVisualSlot(),
                ),
                const SizedBox(height: 8),
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 12.8,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  completed && record!.note.trim().isNotEmpty
                      ? record!.note.trim()
                      : item.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 10.6,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVisualSlot() {
    if (record == null) {
      return Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(11),
          color: theme.surfaceSecondary.withValues(
            alpha: theme.isLight ? 0.55 : 0.42,
          ),
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.add_photo_alternate_outlined,
              size: 20,
              color: theme.textSecondary.withValues(alpha: 0.65),
            ),
            const SizedBox(height: 4),
            Text(
              '点亮瞬间',
              style: ThemeTypography.metaStyle(
                color: theme.textSecondary.withValues(alpha: 0.72),
                fontSize: 10.5,
              ),
            ),
          ],
        ),
      );
    }

    if (photoState == _BucketPhotoVisualState.publicPhoto &&
        photoEntry != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(11),
        child: Image(
          image: PhotoImageProviders.stillForTier(
            photoEntry!.photo.assetPath,
            tier: PhotoDecodeTier.microGrid,
            logicalScreenWidth: screenWidth * 0.45,
            devicePixelRatio: dpr,
            isAnimated: photoEntry!.photo.isAnimatedImage,
          ),
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _buildTextDegradedBadge(
            icon: Icons.auto_awesome_outlined,
            label: '已纪念 · 待补选照片',
            keyName: 'bucket_degraded_badge_${item.id}',
          ),
        ),
      );
    }

    if (photoState == _BucketPhotoVisualState.vaultSealed) {
      return _buildTextDegradedBadge(
        icon: Icons.lock_outline_rounded,
        label: '已点亮 · 暗室珍藏',
        keyName: 'bucket_vault_seal_${item.id}',
      );
    }

    if (photoState == _BucketPhotoVisualState.deletedDegraded) {
      return _buildTextDegradedBadge(
        icon: Icons.auto_awesome_outlined,
        label: '已纪念 · 待补选照片',
        keyName: 'bucket_degraded_badge_${item.id}',
      );
    }

    return _buildTextDegradedBadge(
      icon: Icons.favorite_outline_rounded,
      label: '已文字纪念',
      keyName: 'bucket_text_done_${item.id}',
    );
  }

  Widget _buildTextDegradedBadge({
    required IconData icon,
    required String label,
    required String keyName,
  }) {
    return Container(
      key: ValueKey<String>(keyName),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(11),
        color: theme.accent.withValues(alpha: theme.isLight ? 0.08 : 0.16),
        border: Border.all(
          color: theme.accent.withValues(alpha: 0.28),
          width: theme.cardBorderWidth,
        ),
      ),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 18, color: theme.accent),
          const SizedBox(height: 5),
          Text(
            label,
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.metaStyle(
              color: theme.textPrimary,
              fontSize: 10.6,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

class _BucketQuickLightSheetBody extends StatefulWidget {
  const _BucketQuickLightSheetBody({
    required this.hostContext,
    required this.theme,
    required this.libraryStore,
    required this.ritualsStore,
    required this.entry,
  });

  final BuildContext hostContext;
  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final RitualsStore ritualsStore;
  final LibraryPhotoEntry entry;

  @override
  State<_BucketQuickLightSheetBody> createState() =>
      _BucketQuickLightSheetBodyState();
}

class _BucketQuickLightSheetBodyState
    extends State<_BucketQuickLightSheetBody> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<BucketListItemDef> _orderedCandidates() {
    final state = widget.ritualsStore.bucketList;
    final all = LoveBucketCatalog.mergedItems(state);
    final q = _query.trim().toLowerCase();
    final photo = widget.entry.photo;
    final haystack =
        '${photo.caption} ${photo.location} ${photo.weatherTag} ${widget.entry.album.title}'
            .toLowerCase();

    final scored = <({BucketListItemDef item, int score, bool done})>[];
    for (final item in all) {
      if (q.isNotEmpty &&
          !item.title.toLowerCase().contains(q) &&
          !item.subtitle.toLowerCase().contains(q) &&
          !item.codeLabel.toLowerCase().contains(q)) {
        continue;
      }
      var score = 0;
      for (final tag in item.suggestedVisionTags) {
        final cat = VisionCategory.fromTag(tag);
        if ((cat != null && photo.matchesVisionCategory(cat)) ||
            photo.effectiveAutoTags.contains(tag)) {
          score += 4;
        }
      }
      for (final kw in item.suggestedKeywords) {
        if (haystack.contains(kw.toLowerCase())) {
          score += 2;
        }
      }
      scored.add((
        item: item,
        score: score,
        done: state.isCompleted(item.id),
      ));
    }

    scored.sort((a, b) {
      if (a.done != b.done) return a.done ? 1 : -1;
      final diff = b.score.compareTo(a.score);
      if (diff != 0) return diff;
      return a.item.number.compareTo(b.item.number);
    });
    return scored.map((e) => e.item).toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final media = MediaQuery.of(context);
    final maxH = (media.size.height - media.viewInsets.bottom - 24).clamp(
      280.0,
      media.size.height * 0.82,
    );
    final candidates = _orderedCandidates();
    final state = widget.ritualsStore.bucketList;

    return Padding(
      padding: EdgeInsets.fromLTRB(10, 0, 10, media.viewInsets.bottom + 10),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: Container(
          key: const Key('bucket_quick_light_sheet'),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          decoration: BoxDecoration(
            color: theme.paperFrameBg,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '用这张照片点亮恋爱小事',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.sectionHeadingStyle(
                          color: theme.textPrimary,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    SpringPressable(
                      onTap: () => Navigator.of(context).pop(),
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: theme.surfaceSecondary,
                        ),
                        child: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: theme.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  height: 38,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.cardSurfaceBg,
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: theme.cardBorderWidth,
                    ),
                  ),
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (v) => setState(() => _query = v),
                    style: TextStyle(color: theme.textPrimary, fontSize: 13.5),
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: '搜索想点亮的小事…',
                      hintStyle: TextStyle(
                        color: theme.textSecondary.withValues(alpha: 0.7),
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: candidates.length,
                    separatorBuilder: (_, _) =>
                        Divider(height: 1, color: theme.dividerColor),
                    itemBuilder: (context, idx) {
                      final item = candidates[idx];
                      final done = state.isCompleted(item.id);
                      return ListTile(
                        key: ValueKey<String>('bucket_quick_item_${item.id}'),
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 2,
                          vertical: 2,
                        ),
                        leading: Text(
                          item.codeLabel,
                          style: ThemeTypography.metaStyle(
                            color: done ? theme.textSecondary : theme.accent,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ).copyWith(
                            fontFeatures: ThemeTypography.tabularFigures,
                          ),
                        ),
                        title: Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.bodyStyle(
                            color: theme.textPrimary,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        trailing: Icon(
                          done
                              ? Icons.check_circle_rounded
                              : Icons.add_circle_outline_rounded,
                          size: 18,
                          color: done ? theme.textSecondary : theme.accent,
                        ),
                        onTap: () async {
                          await widget.ritualsStore.completeBucketItem(
                            itemId: item.id,
                            photoId: widget.entry.photo.id,
                            albumId: widget.entry.album.albumId,
                            photoPathSnapshot: widget.entry.photo.assetPath,
                            note: widget.entry.photo.caption,
                          );
                          if (!context.mounted) return;
                          Navigator.of(context).pop();
                          if (widget.hostContext.mounted) {
                            V3HapticsBridge.trigger('heart_bloom');
                            GlassToast.show(
                              widget.hostContext,
                              '已用这张照片点亮「${item.title}」',
                              theme: theme,
                              icon: Icons.auto_awesome_rounded,
                            );
                          }
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
