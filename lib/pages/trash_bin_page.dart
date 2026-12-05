import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/trash_item_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/memory_interaction_store.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/framed_photo_shell.dart';
import '../widgets/glass_toast.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';

/// 《与你同框》V7.0 30 天安全回收站页面：
/// - 统一展示已软删除的单张照片与整本相册，剩余保留天数使用等宽数字呈现；
/// - 消费五维主题（[AdaptivePhotoTheme] + [SurfaceTextureLayer] + [FramedPhotoShell]）；
/// - 支持单条/多选恢复回原相册、二次确认永久删除与一键清空。
class TrashBinPage extends StatefulWidget {
  const TrashBinPage({
    super.key,
    required this.libraryStore,
    required this.interactionStore,
  });

  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;

  @override
  State<TrashBinPage> createState() => _TrashBinPageState();
}

class _TrashBinPageState extends State<TrashBinPage> {
  bool _isSelecting = false;
  bool _busy = false;
  final Set<String> _selectedIds = <String>{};

  GalleryThemeId _effectiveThemeId(AlbumLibraryStore store) {
    if (store.themeAtmosphere == ThemeAtmosphere.velvetDark) {
      return GalleryThemeId.eveningCinema;
    }
    return store.galleryTheme;
  }

  AdaptivePhotoTheme _resolveTheme(AlbumLibraryStore store) {
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: _effectiveThemeId(store),
      ambientTintEnabled: store.ambientTintEnabled,
    );
  }

  void _toggleSelectItem(String itemId) {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      if (_selectedIds.contains(itemId)) {
        _selectedIds.remove(itemId);
      } else {
        _selectedIds.add(itemId);
      }
    });
  }

  void _enterSelectWith(String itemId) {
    V3HapticsBridge.trigger('glass_switch');
    setState(() {
      _isSelecting = true;
      _selectedIds.add(itemId);
    });
  }

  void _toggleSelectMode() {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _isSelecting = !_isSelecting;
      if (!_isSelecting) {
        _selectedIds.clear();
      }
    });
  }

  void _toggleSelectAll(List<TrashItemModel> items) {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      if (_selectedIds.length == items.length) {
        _selectedIds.clear();
      } else {
        _selectedIds
          ..clear()
          ..addAll(items.map((item) => item.id));
      }
    });
  }

  String _formatCountSummary({
    required int albumCount,
    required int itemCount,
    required int totalPhotos,
  }) {
    if (albumCount > 0 && albumCount == itemCount) {
      return '$albumCount 本相册（共 $totalPhotos 张照片）';
    }
    if (albumCount > 0) {
      return '$itemCount 项（含 $albumCount 本相册，共 $totalPhotos 张照片）';
    }
    return '$totalPhotos 张照片';
  }

  String _describeOperationFailure(
    Object error, {
    required String fallback,
  }) {
    if (error is AlbumDeletionException) {
      final cause = error.cause;
      if (cause is PlatformException) {
        return DiagnosticLogService.describeStructuredError(cause.code);
      }
      if (cause is StorageFreezeException) {
        final msg = cause.message.trim();
        if (msg.isNotEmpty) return msg;
      }
    } else if (error is PlatformException) {
      return DiagnosticLogService.describeStructuredError(error.code);
    } else if (error is StorageFreezeException) {
      final msg = error.message.trim();
      if (msg.isNotEmpty) return msg;
    }
    final persistCode = widget.libraryStore.lastPersistenceErrorNotifier.value;
    if (persistCode != null && persistCode.trim().isNotEmpty) {
      return DiagnosticLogService.describeStructuredError(persistCode);
    }
    return fallback;
  }

  Future<void> _restoreItems(
    List<String> itemIds,
    AdaptivePhotoTheme theme,
  ) async {
    if (_busy || itemIds.isEmpty) return;
    final targetItems = widget.libraryStore.trashItems
        .where((item) => itemIds.contains(item.id))
        .toList(growable: false);
    if (targetItems.isEmpty) return;
    final targetAlbumCount = targetItems
        .where((item) => item.kind == TrashItemKind.album)
        .length;
    final targetPhotoTotal = targetItems.fold<int>(
      0,
      (sum, item) => sum + item.totalPhotoCount,
    );

    setState(() => _busy = true);
    try {
      final restored = await widget.libraryStore.restoreTrashItems(itemIds);
      if (!mounted) return;
      setState(() {
        _selectedIds.removeAll(itemIds);
        if (_selectedIds.isEmpty) {
          _isSelecting = false;
        }
      });
      if (restored > 0) {
        V3HapticsBridge.trigger('heart_bloom');
        final summary = _formatCountSummary(
          albumCount: targetAlbumCount,
          itemCount: targetItems.length,
          totalPhotos: targetPhotoTotal > 0 ? targetPhotoTotal : restored,
        );
        GlassToast.show(
          context,
          '已恢复 $summary到原相册',
          theme: theme,
          icon: Icons.restore_rounded,
        );
      } else {
        GlassToast.show(
          context,
          '所选项目已恢复或不再回收站中',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
      }
    } catch (error) {
      if (mounted) {
        final reason = _describeOperationFailure(
          error,
          fallback: '恢复未保存，原项目已保留，请重试',
        );
        GlassToast.show(
          context,
          reason,
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _confirmAndPurgeItems(
    List<String> itemIds,
    AdaptivePhotoTheme theme,
  ) async {
    if (_busy || itemIds.isEmpty) return;
    final items = widget.libraryStore.trashItems
        .where((item) => itemIds.contains(item.id))
        .toList(growable: false);
    if (items.isEmpty) return;
    final albumCount = items
        .where((item) => item.kind == TrashItemKind.album)
        .length;
    final totalPhotos = items.fold<int>(
      0,
      (sum, item) => sum + item.totalPhotoCount,
    );

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        key: const Key('trash_purge_confirm_dialog'),
        backgroundColor: theme.paperFrameBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        title: Text(
          '永久删除所选 ${items.length} 项？',
          style: ThemeTypography.titleStyle(
            color: theme.textPrimary,
            fontSize: 17,
            letterSpacing: theme.pack.titleLetterSpacing * 0.6,
          ),
        ),
        content: SingleChildScrollView(
          child: Text(
            '将彻底清理其中的 $totalPhotos 张照片及本地私有媒体副本，操作完成后无法找回。',
            style: ThemeTypography.bodyStyle(
              color: theme.textSecondary,
              fontSize: 13.5,
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dCtx).pop(false),
            child: Text(
              '取消',
              style: TextStyle(color: theme.textSecondary),
            ),
          ),
          TextButton(
            key: const Key('trash_purge_confirm_btn'),
            onPressed: () => Navigator.of(dCtx).pop(true),
            child: Text(
              '永久删除',
              style: TextStyle(
                color: theme.dangerColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _busy) return;

    setState(() => _busy = true);
    try {
      final purged = await widget.libraryStore.purgeTrashItems(itemIds);
      var cleanupPending = false;
      try {
        await widget.interactionStore.reconcileOrphans(
          widget.libraryStore.collectAllValidPhotoIds(),
        );
      } catch (_) {
        cleanupPending = true;
      }
      if (!mounted) return;
      setState(() {
        _selectedIds.removeAll(itemIds);
        if (_selectedIds.isEmpty) {
          _isSelecting = false;
        }
      });
      V3HapticsBridge.trigger('light_tap');
      if (cleanupPending) {
        GlassToast.show(
          context,
          '已从回收站移除，残留文件清理将在稍后或重启后自动继续',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
      } else if (purged > 0) {
        final summary = _formatCountSummary(
          albumCount: albumCount,
          itemCount: items.length,
          totalPhotos: totalPhotos > 0 ? totalPhotos : purged,
        );
        GlassToast.show(
          context,
          '已永久删除 $summary',
          theme: theme,
          icon: Icons.delete_forever_outlined,
        );
      } else {
        GlassToast.show(
          context,
          '所选项目已删除或不再回收站中',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
      }
    } on AlbumDeletionException catch (error) {
      if (!mounted) return;
      if (error.committed) {
        setState(() {
          _selectedIds.removeAll(itemIds);
          if (_selectedIds.isEmpty) {
            _isSelecting = false;
          }
        });
        GlassToast.show(
          context,
          '已从回收站移除，残留文件清理将在稍后或重启后自动继续',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
      } else {
        final reason = _describeOperationFailure(
          error,
          fallback: '永久删除未保存，原项目已保留，请重试',
        );
        GlassToast.show(
          context,
          reason,
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } catch (error) {
      if (mounted) {
        final reason = _describeOperationFailure(
          error,
          fallback: '永久删除失败，原项目已保留，请稍后重试',
        );
        GlassToast.show(
          context,
          reason,
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _confirmAndEmptyTrash(AdaptivePhotoTheme theme) async {
    if (_busy || !widget.libraryStore.hasTrash) return;
    final snapshotItems = List<TrashItemModel>.from(
      widget.libraryStore.trashItems,
    );
    final entryCount = snapshotItems.length;
    final albumCount = snapshotItems
        .where((item) => item.kind == TrashItemKind.album)
        .length;
    final photoCount = widget.libraryStore.trashCount;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        key: const Key('trash_empty_confirm_dialog'),
        backgroundColor: theme.paperFrameBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        title: Text(
          '一键清空最近删除？',
          style: ThemeTypography.titleStyle(
            color: theme.textPrimary,
            fontSize: 17,
            letterSpacing: theme.pack.titleLetterSpacing * 0.6,
          ),
        ),
        content: SingleChildScrollView(
          child: Text(
            '将永久销毁回收站中全部 $entryCount 项（共 $photoCount 张照片）及本地媒体文件，清空后无法恢复。',
            style: ThemeTypography.bodyStyle(
              color: theme.textSecondary,
              fontSize: 13.5,
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dCtx).pop(false),
            child: Text(
              '再想想',
              style: TextStyle(color: theme.textSecondary),
            ),
          ),
          TextButton(
            key: const Key('trash_empty_confirm_btn'),
            onPressed: () => Navigator.of(dCtx).pop(true),
            child: Text(
              '确认清空',
              style: TextStyle(
                color: theme.dangerColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _busy) return;

    setState(() => _busy = true);
    try {
      final purged = await widget.libraryStore.emptyTrash();
      var cleanupPending = false;
      try {
        await widget.interactionStore.reconcileOrphans(
          widget.libraryStore.collectAllValidPhotoIds(),
        );
      } catch (_) {
        cleanupPending = true;
      }
      if (!mounted) return;
      setState(() {
        _selectedIds.clear();
        _isSelecting = false;
      });
      V3HapticsBridge.trigger('light_tap');
      if (cleanupPending) {
        GlassToast.show(
          context,
          '已从回收站移除，残留文件清理将在稍后或重启后自动继续',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
      } else {
        final summary = _formatCountSummary(
          albumCount: albumCount,
          itemCount: entryCount,
          totalPhotos: photoCount > 0 ? photoCount : purged,
        );
        GlassToast.show(
          context,
          '已清空回收站，释放 $summary',
          theme: theme,
          icon: Icons.cleaning_services_outlined,
        );
      }
    } on AlbumDeletionException catch (error) {
      if (!mounted) return;
      if (error.committed) {
        setState(() {
          _selectedIds.clear();
          _isSelecting = false;
        });
        GlassToast.show(
          context,
          '已从回收站移除，残留文件清理将在稍后或重启后自动继续',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
      } else {
        final reason = _describeOperationFailure(
          error,
          fallback: '清空回收站未保存，原项目已保留，请重试',
        );
        GlassToast.show(
          context,
          reason,
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } catch (error) {
      if (mounted) {
        final reason = _describeOperationFailure(
          error,
          fallback: '清空回收站失败，原项目已保留，请稍后重试',
        );
        GlassToast.show(
          context,
          reason,
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openItemActionSheet(
    TrashItemModel item,
    AdaptivePhotoTheme theme,
  ) async {
    if (_busy) return;
    V3HapticsBridge.trigger('light_tap');
    final title = _itemTitle(item);
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        final maxSheetHeight =
            (MediaQuery.sizeOf(sheetCtx).height * 0.85).clamp(240.0, 480.0);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxSheetHeight),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  color: theme.paperFrameBg,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: theme.cardBorderColor,
                    width: theme.cardBorderWidth,
                  ),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: theme.subtleShadowColor,
                      blurRadius: 24,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
                          child: Column(
                            children: <Widget>[
                              Text(
                                title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.titleStyle(
                                  color: theme.textPrimary,
                                  fontSize: 15.5,
                                  letterSpacing:
                                      theme.pack.titleLetterSpacing * 0.6,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '原属「${item.originalAlbumTitle}」 · 剩余 ${item.remainingDays} 天',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.metaStyle(
                                  color: theme.textSecondary,
                                  fontSize: 12,
                                ).copyWith(
                                  fontFeatures: ThemeTypography.tabularFigures,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: theme.dividerColor),
                        ListTile(
                          key: const Key('trash_item_restore_btn'),
                          leading: Icon(
                            Icons.restore_rounded,
                            color: theme.accent,
                          ),
                          title: Text(
                            item.kind == TrashItemKind.album
                                ? '恢复整本相册（${item.totalPhotoCount} 张）'
                                : '恢复到原相册',
                            style: TextStyle(color: theme.textPrimary),
                          ),
                          onTap: () => Navigator.of(sheetCtx).pop('restore'),
                        ),
                        Divider(height: 1, color: theme.dividerColor),
                        ListTile(
                          key: const Key('trash_item_purge_btn'),
                          leading: Icon(
                            Icons.delete_forever_outlined,
                            color: theme.dangerColor,
                          ),
                          title: Text(
                            '立即永久删除',
                            style: TextStyle(color: theme.dangerColor),
                          ),
                          subtitle: Text(
                            '彻底销毁本地文件，不可恢复',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: theme.textSecondary,
                            ),
                          ),
                          onTap: () => Navigator.of(sheetCtx).pop('purge'),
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
    if (action == 'restore') {
      await _restoreItems(<String>[item.id], theme);
    } else if (action == 'purge') {
      await _confirmAndPurgeItems(<String>[item.id], theme);
    }
  }

  String _itemTitle(TrashItemModel item) {
    if (item.kind == TrashItemKind.album) {
      final title = item.album?.title.trim() ?? '';
      return title.isNotEmpty ? title : item.originalAlbumTitle;
    }
    final caption = item.photo?.caption.trim() ?? '';
    return caption.isNotEmpty ? caption : item.originalAlbumTitle;
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024 * 1024) {
      final kb = (bytes / 1024).clamp(1, 999).toStringAsFixed(0);
      return '$kb KB';
    }
    final mb = (bytes / (1024 * 1024)).toStringAsFixed(1);
    return '$mb MB';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.libraryStore,
      builder: (context, _) {
        final store = widget.libraryStore;
        final theme = _resolveTheme(store);
        final items = store.trashItems;
        final validIds = items.map((e) => e.id).toSet();
        _selectedIds.removeWhere((id) => !validIds.contains(id));
        if (items.isEmpty && _isSelecting) {
          _isSelecting = false;
        }

        final safeBottom = MediaQuery.paddingOf(context).bottom;
        final screenWidth = MediaQuery.sizeOf(context).width;
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final sizeLabel = _formatBytes(store.trashEstimatedBytes);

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
            backgroundColor: theme.canvasBase,
            body: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                Positioned.fill(
                  child: SurfaceTextureLayer(theme: theme),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _buildHeaderBar(
                      theme: theme,
                      items: items,
                      totalPhotos: store.trashCount,
                      sizeLabel: sizeLabel,
                    ),
                    Expanded(
                      child: items.isEmpty
                          ? _buildEmptyState(theme, safeBottom)
                          : _buildTrashGrid(
                              theme: theme,
                              items: items,
                              screenWidth: screenWidth,
                              dpr: dpr,
                              safeBottom: safeBottom,
                            ),
                    ),
                  ],
                ),
                if (_isSelecting && items.isNotEmpty)
                  Positioned(
                    left: 16,
                    right: 16,
                    bottom: safeBottom + 14,
                    child: RepaintBoundary(
                      child: _buildSelectionBar(theme: theme, items: items),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildHeaderBar({
    required AdaptivePhotoTheme theme,
    required List<TrashItemModel> items,
    required int totalPhotos,
    required String sizeLabel,
  }) {
    final subtitleParts = <String>[
      '最多保留 30 天',
      '共 ${items.length} 项（$totalPhotos 张）',
      if (sizeLabel.isNotEmpty) '约 $sizeLabel',
    ];

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Row(
          children: <Widget>[
            Semantics(
              button: true,
              label: '返回',
              child: SpringPressable(
                onTap: () => Navigator.of(context).pop(),
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: theme.glassFill,
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: 0.7,
                    ),
                  ),
                  child: Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 17,
                    color: theme.textPrimary,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    '最近删除',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.titleStyle(
                      color: theme.textPrimary,
                      fontSize: 19,
                      letterSpacing: theme.pack.titleLetterSpacing * 0.7,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitleParts.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 11.5,
                    ).copyWith(
                      fontFeatures: ThemeTypography.tabularFigures,
                    ),
                  ),
                ],
              ),
            ),
            if (items.isNotEmpty) ...<Widget>[
              const SizedBox(width: 8),
              MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.15,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    SpringPressable(
                      key: const Key('trash_select_toggle_btn'),
                      onTap: _busy ? () {} : _toggleSelectMode,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: _isSelecting
                              ? theme.accent.withValues(alpha: 0.18)
                              : theme.glassFill,
                          border: Border.all(
                            color: _isSelecting
                                ? theme.accent.withValues(alpha: 0.45)
                                : theme.cardBorderColor,
                            width: 0.7,
                          ),
                        ),
                        child: Text(
                          _isSelecting ? '完成' : '选择',
                          style: AppTheme.bodyStyle.copyWith(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: _isSelecting
                                ? theme.accent
                                : theme.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    SpringPressable(
                      key: const Key('trash_empty_btn'),
                      onTap: _busy ? () {} : () => _confirmAndEmptyTrash(theme),
                      borderRadius: 999,
                      rippleColor: theme.dangerColor,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.dangerColor.withValues(alpha: 0.12),
                          border: Border.all(
                            color: theme.dangerColor.withValues(alpha: 0.35),
                            width: 0.7,
                          ),
                        ),
                        child: Text(
                          '清空',
                          style: AppTheme.bodyStyle.copyWith(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: theme.dangerColor,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(AdaptivePhotoTheme theme, double safeBottom) {
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(28, 20, 28, safeBottom + 40),
        child: Container(
          padding: const EdgeInsets.fromLTRB(24, 28, 24, 28),
          decoration: BoxDecoration(
            color: theme.cardSurfaceBg,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: theme.subtleShadowColor,
                blurRadius: 20,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.accent.withValues(
                    alpha: theme.isLight ? 0.12 : 0.20,
                  ),
                ),
                child: Icon(
                  Icons.auto_delete_outlined,
                  size: 26,
                  color: theme.accent,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                '最近删除空空如也',
                textAlign: TextAlign.center,
                style: ThemeTypography.titleStyle(
                  color: theme.textPrimary,
                  fontSize: 17,
                  letterSpacing: theme.pack.titleLetterSpacing * 0.6,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '删除的照片和相册会在这里保留 30 天，随时可以一键恢复回原相册；到期后将自动彻底释放空间。',
                textAlign: TextAlign.center,
                style: ThemeTypography.bodyStyle(
                  color: theme.textSecondary,
                  fontSize: 13,
                  height: 1.55,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTrashGrid({
    required AdaptivePhotoTheme theme,
    required List<TrashItemModel> items,
    required double screenWidth,
    required double dpr,
    required double safeBottom,
  }) {
    final crossAxisCount = screenWidth >= 600 ? 3 : 2;
    const horizontalPadding = 16.0;
    const spacing = 12.0;
    final cellWidth =
        (screenWidth - horizontalPadding * 2 - spacing * (crossAxisCount - 1)) /
        crossAxisCount;

    return CustomScrollView(
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      slivers: <Widget>[
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                color: theme.cardSurfaceBg,
                border: Border.all(color: theme.cardBorderColor, width: 0.7),
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.schedule_rounded,
                    size: 15,
                    color: theme.accent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '超过 30 天将自动彻底删除；轻点可恢复或销毁，长按多选',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: horizontalPadding),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: crossAxisCount,
              crossAxisSpacing: spacing,
              mainAxisSpacing: spacing,
              mainAxisExtent:
                  cellWidth +
                  (56.0 * MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 1.15))
                      .ceilToDouble() +
                  8.0,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                final item = items[index];
                return _buildTrashCard(
                  item: item,
                  theme: theme,
                  cellWidth: cellWidth,
                  dpr: dpr,
                );
              },
              childCount: items.length,
            ),
          ),
        ),
        SliverToBoxAdapter(
          child: SizedBox(height: safeBottom + (_isSelecting ? 98 : 28)),
        ),
      ],
    );
  }

  Widget _buildTrashCard({
    required TrashItemModel item,
    required AdaptivePhotoTheme theme,
    required double cellWidth,
    required double dpr,
  }) {
    final selected = _selectedIds.contains(item.id);
    final coverPhoto = item.kind == TrashItemKind.album
        ? item.album?.coverPhotoOrNull
        : item.photo;
    final remainingDays = item.remainingDays;
    final urgent = remainingDays <= 3;

    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    return Semantics(
      button: true,
      selected: selected,
      label: '${_itemTitle(item)}，剩余 $remainingDays 天',
      child: GestureDetector(
        key: ValueKey<String>('trash_card_${item.id}'),
        onTap: _busy
            ? null
            : () {
                if (_isSelecting) {
                  _toggleSelectItem(item.id);
                } else {
                  _openItemActionSheet(item, theme);
                }
              },
        onLongPress: _busy ? null : () => _enterSelectWith(item.id),
        child: AnimatedScale(
          scale: selected ? 0.965 : 1.0,
          duration: disableAnimations
              ? Duration.zero
              : const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          child: FramedPhotoShell(
            theme: theme,
            compact: true,
            footer: MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.15,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      _itemTitle(item),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.bodyStyle(
                        color: theme.textPrimary,
                        fontSize: 12.2,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 1.5),
                    Text(
                      item.kind == TrashItemKind.album
                          ? '整本相册 · ${item.totalPhotoCount} 张'
                          : '原属：${item.originalAlbumTitle}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 10.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            child: AspectRatio(
              aspectRatio: 1.0,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  _buildCoverImage(
                    photo: coverPhoto,
                    theme: theme,
                    cellWidth: cellWidth,
                    dpr: dpr,
                  ),
                  if (item.kind == TrashItemKind.album)
                    Positioned(
                      top: 6,
                      left: 6,
                      child: IgnorePointer(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: AppTheme.warmScrimDark.withValues(
                              alpha: 0.68,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              const Icon(
                                Icons.collections_outlined,
                                size: 11,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                '相册 · ${item.totalPhotoCount}',
                                style: ThemeTypography.metaStyle(
                                  color: Colors.white,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w500,
                                ).copyWith(
                                  fontFeatures: ThemeTypography.tabularFigures,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  else if (coverPhoto != null && coverPhoto.isMotion)
                    Positioned(
                      top: 6,
                      left: 6,
                      child: IgnorePointer(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5.5,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: AppTheme.warmScrimDark.withValues(
                              alpha: 0.64,
                            ),
                          ),
                          child: Text(
                            coverPhoto.isAnimatedImage ? 'GIF' : 'LIVE',
                            style: ThemeTypography.metaStyle(
                              color: Colors.white,
                              fontSize: 9,
                              letterSpacing: 0.6,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6.5,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: urgent
                              ? theme.dangerColor.withValues(alpha: 0.88)
                              : AppTheme.warmScrimDark.withValues(alpha: 0.68),
                        ),
                        child: Text(
                          '剩余 $remainingDays 天',
                          style: ThemeTypography.metaStyle(
                            color: urgent ? theme.pack.onAccent : Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                          ).copyWith(
                            fontFeatures: ThemeTypography.tabularFigures,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (_isSelecting)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: selected
                              ? theme.accent
                              : AppTheme.warmScrimDark.withValues(alpha: 0.45),
                          border: Border.all(
                            color: selected ? theme.accent : Colors.white,
                            width: 1.5,
                          ),
                        ),
                        child: selected
                            ? Icon(
                                Icons.check_rounded,
                                size: 14,
                                color: theme.onAccent,
                              )
                            : null,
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

  Widget _buildCoverImage({
    required PhotoItem? photo,
    required AdaptivePhotoTheme theme,
    required double cellWidth,
    required double dpr,
  }) {
    if (photo == null || photo.assetPath.trim().isEmpty) {
      return ColoredBox(
        color: theme.surfaceSecondary,
        child: Center(
          child: Icon(
            Icons.photo_library_outlined,
            size: 28,
            color: theme.textSecondary.withValues(alpha: 0.65),
          ),
        ),
      );
    }
    return Image(
      image: PhotoImageProviders.stillForTier(
        photo.assetPath,
        tier: PhotoDecodeTier.microGrid,
        logicalScreenWidth: cellWidth,
        devicePixelRatio: dpr,
        isAnimated: photo.isAnimatedImage,
        sha256: photo.sha256,
      ),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (context, _, _) => ColoredBox(
        color: theme.surfaceSecondary,
        child: Center(
          child: Icon(
            Icons.broken_image_outlined,
            size: 24,
            color: theme.textSecondary.withValues(alpha: 0.65),
          ),
        ),
      ),
    );
  }

  Widget _buildSelectionBar({
    required AdaptivePhotoTheme theme,
    required List<TrashItemModel> items,
  }) {
    final selectedCount = _selectedIds.length;
    final allSelected = selectedCount == items.length && items.isNotEmpty;
    final hasSelection = selectedCount > 0 && !_busy;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: theme.glassFillElevated,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: theme.subtleShadowColor,
              blurRadius: 20,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Row(
          children: <Widget>[
            SpringPressable(
              key: const Key('trash_select_all_btn'),
              onTap: _busy ? () {} : () => _toggleSelectAll(items),
              borderRadius: 999,
              rippleColor: theme.accent,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Text(
                  allSelected ? '全不选' : '全选($selectedCount)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.bodyStyle.copyWith(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: theme.textPrimary,
                    fontFeatures: ThemeTypography.tabularFigures,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      SpringPressable(
                        key: const Key('trash_restore_btn'),
                        onTap: hasSelection
                            ? () => _restoreItems(
                                  _selectedIds.toList(growable: false),
                                  theme,
                                )
                            : () {},
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: hasSelection
                                ? theme.accent
                                : theme.accent.withValues(alpha: 0.25),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.restore_rounded,
                                size: 15,
                                color: theme.onAccent,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '恢复',
                                style: AppTheme.bodyStyle.copyWith(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: theme.onAccent,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SpringPressable(
                        key: const Key('trash_purge_btn'),
                        onTap: hasSelection
                            ? () => _confirmAndPurgeItems(
                                  _selectedIds.toList(growable: false),
                                  theme,
                                )
                            : () {},
                        borderRadius: 999,
                        rippleColor: theme.dangerColor,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: hasSelection
                                ? theme.dangerColor.withValues(alpha: 0.16)
                                : theme.dangerColor.withValues(alpha: 0.08),
                            border: Border.all(
                              color: hasSelection
                                  ? theme.dangerColor.withValues(alpha: 0.45)
                                  : theme.dangerColor.withValues(alpha: 0.20),
                              width: 0.7,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.delete_forever_outlined,
                                size: 15,
                                color: hasSelection
                                    ? theme.dangerColor
                                    : theme.dangerColor.withValues(alpha: 0.45),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '永久删除',
                                style: AppTheme.bodyStyle.copyWith(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: hasSelection
                                      ? theme.dangerColor
                                      : theme.dangerColor.withValues(
                                          alpha: 0.45,
                                        ),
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
            ),
          ],
        ),
        ),
      ),
    );
  }
}
