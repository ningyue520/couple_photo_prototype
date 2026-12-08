import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/trash_item_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/memory_interaction_store.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/framed_photo_shell.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_modal_sheet.dart';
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
  bool _dialogOpen = false;
  final Set<String> _selectedIds = <String>{};

  GalleryThemeId _effectiveThemeId(AlbumLibraryStore store) {
    return store.effectiveGalleryTheme();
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
    if (_busy || _dialogOpen || itemIds.isEmpty) return;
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

    _dialogOpen = true;
    final bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (dCtx) => AlertDialog(
          key: const Key('trash_purge_confirm_dialog'),
          scrollable: true,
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
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                Navigator.of(dCtx).pop(false);
              },
              child: Text(
                '取消',
                style: TextStyle(color: theme.textSecondary),
              ),
            ),
            TextButton(
              key: const Key('trash_purge_confirm_btn'),
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                Navigator.of(dCtx).pop(true);
              },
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
    } finally {
      _dialogOpen = false;
    }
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
    if (_busy || _dialogOpen || !widget.libraryStore.hasTrash) return;
    final snapshotItems = List<TrashItemModel>.from(
      widget.libraryStore.trashItems,
    );
    final entryCount = snapshotItems.length;
    final albumCount = snapshotItems
        .where((item) => item.kind == TrashItemKind.album)
        .length;
    final photoCount = widget.libraryStore.trashCount;

    _dialogOpen = true;
    final bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (dCtx) => AlertDialog(
          key: const Key('trash_empty_confirm_dialog'),
          scrollable: true,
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
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                Navigator.of(dCtx).pop(false);
              },
              child: Text(
                '再想想',
                style: TextStyle(color: theme.textSecondary),
              ),
            ),
            TextButton(
              key: const Key('trash_empty_confirm_btn'),
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                Navigator.of(dCtx).pop(true);
              },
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
    } finally {
      _dialogOpen = false;
    }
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
    if (_busy || _dialogOpen) return;
    V3HapticsBridge.trigger('light_tap');
    final title = _itemTitle(item);
    _dialogOpen = true;
    final String? action;
    try {
      action = await showGalleryModalSheet<String>(
        context: context,
        theme: theme,
        title: title,
        subtitle: '原属「${item.originalAlbumTitle}」 · 剩余 ${item.remainingDays} 天',
        maxHeightFactor: 0.72,
        contentPadding: EdgeInsets.zero,
        themeListenable: widget.libraryStore,
        themeResolver: () => _resolveTheme(widget.libraryStore),
        builder: (sheetCtx) {
          final sheetTheme = GalleryModalSheetScope.themeOf(sheetCtx) ?? theme;
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Divider(height: 1, color: sheetTheme.dividerColor),
                ListTile(
                  key: const Key('trash_item_restore_btn'),
                  leading: Icon(Icons.restore_rounded, color: sheetTheme.accent),
                  title: Text(
                    item.kind == TrashItemKind.album
                        ? '恢复整本相册（${item.totalPhotoCount} 张）'
                        : '恢复到原相册',
                    style: ThemeTypography.bodyStyle(
                      color: sheetTheme.textPrimary,
                      fontSize: 14.5,
                    ),
                  ),
                  onTap: () {
                    if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
                    Navigator.of(sheetCtx).pop('restore');
                  },
                ),
                Divider(height: 1, color: sheetTheme.dividerColor),
                ListTile(
                  key: const Key('trash_item_purge_btn'),
                  leading: Icon(
                    Icons.delete_forever_outlined,
                    color: sheetTheme.dangerColor,
                  ),
                  title: Text(
                    '立即永久删除',
                    style: ThemeTypography.bodyStyle(
                      color: sheetTheme.dangerColor,
                      fontSize: 14.5,
                    ),
                  ),
                  subtitle: Text(
                    '彻底销毁本地文件，不可恢复',
                    style: ThemeTypography.metaStyle(
                      fontSize: 11.5,
                      color: sheetTheme.textSecondary,
                    ),
                  ),
                  onTap: () {
                    if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
                    Navigator.of(sheetCtx).pop('purge');
                  },
                ),
                const SizedBox(height: 8),
              ],
            ),
          );
        },
      );
    } finally {
      _dialogOpen = false;
    }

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
        final validSelectedIds = _selectedIds.intersection(validIds);
        final bool effectiveSelecting = _isSelecting && items.isNotEmpty;
        if (validSelectedIds.length != _selectedIds.length ||
            (items.isEmpty && _isSelecting)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final currentValid = widget.libraryStore.trashItems
                .map((e) => e.id)
                .toSet();
            final pruned = _selectedIds.intersection(currentValid);
            final shouldExitSelect =
                widget.libraryStore.trashItems.isEmpty && _isSelecting;
            if (pruned.length != _selectedIds.length || shouldExitSelect) {
              setState(() {
                _selectedIds
                  ..clear()
                  ..addAll(pruned);
                if (shouldExitSelect) {
                  _isSelecting = false;
                }
              });
            }
          });
        }

        final spec = AppWindowSpec.of(context);
        final bool isTablet = spec.isTabletDevice;
        final mediaPadding = MediaQuery.paddingOf(context);
        final safeBottom = mediaPadding.bottom;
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
          child: PopScope(
            canPop: !_busy && !effectiveSelecting,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && !_busy && _isSelecting) {
                setState(() {
                  _isSelecting = false;
                  _selectedIds.clear();
                });
              }
            },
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
                        spec: spec,
                        items: items,
                        totalPhotos: store.trashCount,
                        sizeLabel: sizeLabel,
                        effectiveSelecting: effectiveSelecting,
                      ),
                      Expanded(
                        child: items.isEmpty
                            ? _buildEmptyState(
                                theme,
                                spec,
                                isTablet: isTablet,
                              )
                            : _buildTrashGrid(
                                theme: theme,
                                spec: spec,
                                items: items,
                                selectedIds: validSelectedIds,
                                effectiveSelecting: effectiveSelecting,
                                dpr: dpr,
                                safePadding: mediaPadding,
                              ),
                      ),
                    ],
                  ),
                  if (effectiveSelecting)
                    Positioned(
                      left: mediaPadding.left + 16,
                      right: mediaPadding.right + 16,
                      bottom: safeBottom + 14,
                      child: Center(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: (isTablet || spec.isPhoneLandscape)
                                ? 560.0
                                : double.infinity,
                          ),
                          child: RepaintBoundary(
                            child: _buildSelectionBar(
                              theme: theme,
                              items: items,
                              selectedIds: validSelectedIds,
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

  Widget _buildHeaderBar({
    required AdaptivePhotoTheme theme,
    required AppWindowSpec spec,
    required List<TrashItemModel> items,
    required int totalPhotos,
    required String sizeLabel,
    required bool effectiveSelecting,
  }) {
    final subtitleParts = <String>[
      '共 ${items.length} 项 · $totalPhotos 张',
      if (sizeLabel.isNotEmpty) '约 $sizeLabel',
    ];
    final double hPad = spec.isTabletDevice ? spec.horizontalPadding : 16.0;

    return SafeArea(
      bottom: false,
      child: AppResponsiveStage(
        spec: spec,
        horizontalPadding: hPad,
        topPadding: spec.isCompactHeight ? 4 : 8,
        bottomPadding: spec.isCompactHeight ? 4 : 8,
        child: Row(
          children: <Widget>[
            GalleryBackButton(
              theme: theme,
              enabled: !_busy,
              tooltip: effectiveSelecting ? '退出多选' : '返回',
              onTap: () {
                if (_busy) return;
                if (effectiveSelecting) {
                  setState(() {
                    _isSelecting = false;
                    _selectedIds.clear();
                  });
                  return;
                }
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
              Flexible(
                flex: 0,
                child: clampResponsiveTextScale(
                  context: context,
                  maxScale: 1.15,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Semantics(
                        button: true,
                        enabled: !_busy,
                        excludeSemantics: true,
                        label: effectiveSelecting ? '退出多选' : '批量选择',
                        child: Opacity(
                          opacity: _busy ? 0.45 : 1.0,
                          child: SpringPressable(
                            key: const Key('trash_select_toggle_btn'),
                            onTap: _busy ? null : _toggleSelectMode,
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: Container(
                              constraints: const BoxConstraints(
                                minWidth: 44,
                                minHeight: 44,
                              ),
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 13,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: effectiveSelecting
                                    ? theme.accent.withValues(alpha: 0.18)
                                    : theme.glassFill,
                                border: Border.all(
                                  color: effectiveSelecting
                                      ? theme.accent.withValues(alpha: 0.45)
                                      : theme.cardBorderColor,
                                  width: 0.7,
                                ),
                              ),
                              child: Text(
                                effectiveSelecting ? '完成' : '选择',
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.bodyStyle.copyWith(
                                  fontSize: 12.2,
                                  fontWeight: FontWeight.w500,
                                  color: effectiveSelecting
                                      ? theme.accent
                                      : theme.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Semantics(
                        button: true,
                        enabled: !_busy,
                        excludeSemantics: true,
                        label: '一键清空最近删除',
                        child: Opacity(
                          opacity: _busy ? 0.45 : 1.0,
                          child: SpringPressable(
                            key: const Key('trash_empty_btn'),
                            onTap: _busy
                                ? null
                                : () => _confirmAndEmptyTrash(theme),
                            borderRadius: 999,
                            rippleColor: theme.dangerColor,
                            child: Container(
                              constraints: const BoxConstraints(
                                minWidth: 44,
                                minHeight: 44,
                              ),
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 13,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: theme.dangerColor.withValues(
                                  alpha: 0.12,
                                ),
                                border: Border.all(
                                  color: theme.dangerColor.withValues(
                                    alpha: 0.35,
                                  ),
                                  width: 0.7,
                                ),
                              ),
                              child: Text(
                                '清空',
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: AppTheme.bodyStyle.copyWith(
                                  fontSize: 12.2,
                                  fontWeight: FontWeight.w500,
                                  color: theme.dangerColor,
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
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(
    AdaptivePhotoTheme theme,
    AppWindowSpec spec, {
    required bool isTablet,
  }) {
    final bool compactH = spec.isCompactHeight;
    return SafeArea(
      top: false,
      child: Center(
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(
            28,
            compactH ? 10 : 20,
            28,
            compactH ? 16 : 24,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: (isTablet || spec.isPhoneLandscape)
                  ? 520.0
                  : double.infinity,
            ),
            child: Container(
              padding: EdgeInsets.fromLTRB(
                24,
                compactH ? 18 : 28,
                24,
                compactH ? 18 : 28,
              ),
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
                    width: compactH ? 46 : 56,
                    height: compactH ? 46 : 56,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: theme.accent.withValues(
                        alpha: theme.isLight ? 0.12 : 0.20,
                      ),
                    ),
                    child: Icon(
                      Icons.auto_delete_outlined,
                      size: compactH ? 22 : 26,
                      color: theme.accent,
                    ),
                  ),
                  SizedBox(height: compactH ? 10 : 16),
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
                  SizedBox(height: compactH ? 6 : 8),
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
        ),
      ),
    );
  }

  Widget _buildTrashGrid({
    required AdaptivePhotoTheme theme,
    required AppWindowSpec spec,
    required List<TrashItemModel> items,
    required Set<String> selectedIds,
    required bool effectiveSelecting,
    required double dpr,
    required EdgeInsets safePadding,
  }) {
    final double horizontalPadding = spec.isTabletDevice
        ? spec.horizontalPadding
        : 16.0;
    final double spacing = spec.isTabletDevice ? 14.0 : 12.0;
    final double safeBottom = safePadding.bottom;
    final double clampedScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 1.15);

    return SafeArea(
      top: false,
      bottom: false,
      child: CustomScrollView(
        key: const PageStorageKey<String>('trash_bin_grid_scroll'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: <Widget>[
          buildResponsiveStageSliver(
            spec: spec,
            horizontalPadding: horizontalPadding,
            topPadding: 2,
            bottomPadding: 12,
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
          SliverLayoutBuilder(
            builder: (context, constraints) {
              final double crossExtent = constraints.crossAxisExtent;
              final double stageWidth = spec.contentMaxWidth.isFinite
                  ? math.min(crossExtent, spec.contentMaxWidth)
                  : crossExtent;
              final double outerSide = math.max(
                0.0,
                (crossExtent - stageWidth) / 2.0,
              );
              final double totalH = outerSide + horizontalPadding;
              final double availW = math.max(
                120.0,
                stageWidth - horizontalPadding * 2,
              );
              final int crossAxisCount = spec.gridColumnsForWidth(
                availW,
                targetTileWidth: 158.0,
                minCols: 2,
                maxCols: 6,
              );
              final double cellWidth =
                  (availW - spacing * (crossAxisCount - 1)) / crossAxisCount;
              // FramedPhotoShell(compact:true) 的内照片区宽 = cellWidth - 14 - 2*border，
              // 照片高比 cellWidth 矮约 15dp，加上顶 pad(7) + 边框(2) + footer(~36~43dp)，
              // 精准校准为 cellWidth + (10 + 35*scale) 彻底消除每卡底约 25dp 死白边。
              final double mainAxisExtent =
                  cellWidth + (10.0 + 35.0 * clampedScale).ceilToDouble();

              return SliverPadding(
                padding: EdgeInsets.fromLTRB(totalH, 0, totalH, 0),
                sliver: SliverGrid(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: crossAxisCount,
                    crossAxisSpacing: spacing,
                    mainAxisSpacing: spacing,
                    mainAxisExtent: mainAxisExtent,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final item = items[index];
                      return _buildTrashCard(
                        item: item,
                        theme: theme,
                        selected: selectedIds.contains(item.id),
                        effectiveSelecting: effectiveSelecting,
                        cellWidth: cellWidth,
                        dpr: dpr,
                      );
                    },
                    childCount: items.length,
                  ),
                ),
              );
            },
          ),
          SliverToBoxAdapter(
            child: SizedBox(height: safeBottom + (effectiveSelecting ? 98 : 28)),
          ),
        ],
      ),
    );
  }

  Widget _buildTrashCard({
    required TrashItemModel item,
    required AdaptivePhotoTheme theme,
    required bool selected,
    required bool effectiveSelecting,
    required double cellWidth,
    required double dpr,
  }) {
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
                if (effectiveSelecting) {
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
          child: clampResponsiveTextScale(
            context: context,
            maxScale: 1.15,
            child: FramedPhotoShell(
              theme: theme,
              compact: true,
              footer: Padding(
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
                        right: effectiveSelecting ? 34 : 6,
                        child: Align(
                          alignment: Alignment.topLeft,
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
                                  Icon(
                                    Icons.collections_outlined,
                                    size: 11,
                                    color: theme.onScrim,
                                  ),
                                  const SizedBox(width: 3),
                                  Flexible(
                                    child: Text(
                                      '相册 · ${item.totalPhotoCount}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.metaStyle(
                                        color: theme.onScrim,
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w500,
                                      ).copyWith(
                                        fontFeatures:
                                            ThemeTypography.tabularFigures,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      )
                    else if (coverPhoto != null && coverPhoto.isMotion)
                      Positioned(
                        top: 6,
                        left: 6,
                        right: effectiveSelecting ? 34 : 6,
                        child: Align(
                          alignment: Alignment.topLeft,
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
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.metaStyle(
                                  color: theme.onScrim,
                                  fontSize: 9,
                                  letterSpacing: 0.6,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    Positioned(
                      left: 6,
                      right: 6,
                      bottom: 6,
                      child: Align(
                        alignment: Alignment.bottomRight,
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
                                  : AppTheme.warmScrimDark.withValues(
                                      alpha: 0.68,
                                    ),
                            ),
                            child: Text(
                              '剩余 $remainingDays 天',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.metaStyle(
                                color: urgent ? theme.onDanger : theme.onScrim,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                              ).copyWith(
                                fontFeatures: ThemeTypography.tabularFigures,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (effectiveSelecting)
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
                                : AppTheme.warmScrimDark.withValues(
                                    alpha: 0.45,
                                  ),
                            border: Border.all(
                              color: selected ? theme.accent : theme.onScrim,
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
    required Set<String> selectedIds,
  }) {
    final selectedCount = selectedIds.length;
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
              Semantics(
                button: true,
                enabled: !_busy,
                excludeSemantics: true,
                label: allSelected ? '取消全选' : '全选回收站项目',
                child: Opacity(
                  opacity: _busy ? 0.45 : 1.0,
                  child: SpringPressable(
                    key: const Key('trash_select_all_btn'),
                    onTap: _busy ? null : () => _toggleSelectAll(items),
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 4,
                      ),
                      child: Text(
                        allSelected ? '全不选' : '全选 $selectedCount',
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
                        Semantics(
                          button: true,
                          enabled: hasSelection,
                          excludeSemantics: true,
                          label: '恢复所选项目',
                          child: SpringPressable(
                            key: const Key('trash_restore_btn'),
                            onTap: hasSelection
                                ? () => _restoreItems(
                                    selectedIds.toList(growable: false),
                                    theme,
                                  )
                                : null,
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
                        ),
                        const SizedBox(width: 8),
                        Semantics(
                          button: true,
                          enabled: hasSelection,
                          excludeSemantics: true,
                          label: '永久删除所选项目',
                          child: SpringPressable(
                            key: const Key('trash_purge_btn'),
                            onTap: hasSelection
                                ? () => _confirmAndPurgeItems(
                                    selectedIds.toList(growable: false),
                                    theme,
                                  )
                                : null,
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
                                      ? theme.dangerColor.withValues(
                                          alpha: 0.45,
                                        )
                                      : theme.dangerColor.withValues(
                                          alpha: 0.20,
                                        ),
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
                                        : theme.dangerColor.withValues(
                                            alpha: 0.45,
                                          ),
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
