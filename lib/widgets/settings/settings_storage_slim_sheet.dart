import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../services/album_library_store.dart';
import '../../services/duplicate_photo_merge_service.dart';
import '../../services/memory_interaction_store.dart';
import '../../services/rituals_store.dart';
import '../../services/sync/couple_space_store.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../gallery_modal_sheet.dart';
import '../glass_toast.dart';
import '../optical_surface_card.dart';
import '../spring_pressable.dart';

/// 根据重复原图合并结果生成清晰的用户提示（R7：准确区分漂移中止、实况冲突与无健康主件，绝不误报「已合并 0 组且互动全部保留」）。
String buildDuplicateMergeToastMessage(DuplicateMergeResult result) {
  final skipNotes = <String>[
    if (result.abortedDriftCount > 0)
      '${result.abortedDriftCount} 组因图库或互动有变动已中止',
    if (result.skippedMotionConflictCount > 0)
      '${result.skippedMotionConflictCount} 组因同册存在不同或暂不可读实况已跳过',
    if (result.skippedInvalidCanonicalCount > 0)
      '${result.skippedInvalidCanonicalCount} 组因未检测到健康原图主件已跳过',
  ];

  if (result.mergedGroupCount == 0) {
    if (skipNotes.isNotEmpty) {
      return '未执行合并：${skipNotes.join('；')}，原图与互动均已保留';
    }
    if (result.skippedAlreadyMergedCount > 0) {
      return '所选重复组已完成过合并，无需重复处理';
    }
    return '当前没有可合并的重复记录';
  }

  final freed = LibraryMaintenanceHelper.formatBytes(result.reclaimedBytes);
  final baseText = result.deletedPhysicalFileCount > 0
      ? '已合并 ${result.mergedGroupCount} 组，清理 ${result.deletedPhysicalFileCount} 个副本，释放 $freed'
      : '已合并 ${result.mergedGroupCount} 组重复记录，互动已全部保留';
  final notes = <String>[
    if (result.protectedSkippedFileCount > 0)
      '${result.protectedSkippedFileCount} 个仍受引用保护已保留',
    if (result.alreadyAbsentFileCount > 0)
      '${result.alreadyAbsentFileCount} 个副本此前已不存在',
    if (result.failedPhysicalDeleteCount > 0)
      '${result.failedPhysicalDeleteCount} 个副本清理失败已保留保护',
    ...skipNotes,
  ];
  return notes.isEmpty ? baseText : '$baseText（${notes.join('，')}）';
}

/// 从设置「存储空间 5 舱明细」点击「原图」或「实况」行呼出空间瘦身管家弹层。
///
/// 严格守住 UI 零臃肿红线：
/// - 复用统一 `showGalleryModalSheet` 壳层，不新建独立一级页面或首页入口；
/// - 内部列表全部采用 `CustomScrollView` + 定高 `SliverFixedExtentList`（`0 shrinkWrap`）；
/// - 合并操作复用 `GalleryActionDialog` 二次确认，并要求先确认落盘及全引用复查后才删多余副本。
Future<void> showStorageSlimSheet({
  required BuildContext context,
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  RitualsStore? ritualsStore,
  CoupleSpaceStore? coupleSpaceStore,
  StorageSlimFocusMode initialFocusMode = StorageSlimFocusMode.allPhotos,
  DuplicateLibraryCommitCallback? commitLibraryRewrite,
  DuplicateMediaReferenceGuard? referenceGuard,
  LocalMediaFileDeleter? fileDeleter,
  bool enablePhysicalDeletion = true,
  Map<String, int>? fileSizeOverrides,
}) {
  return showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    sheetKey: const Key('settings_storage_slim_sheet'),
    title: initialFocusMode == StorageSlimFocusMode.motionOnly
        ? '实况空间与重复原图'
        : '重复原图与空间排行',
    subtitle: '仅扫描公开图库 · 合并保留册关系与全部互动',
    showCloseButton: true,
    maxHeightFactor: 0.86,
    presentation: GallerySheetPresentation.auto,
    contentPadding: EdgeInsets.zero,
    builder: (_) => SettingsStorageSlimSheet(
      theme: theme,
      libraryStore: libraryStore,
      interactionStore: interactionStore,
      ritualsStore: ritualsStore,
      coupleSpaceStore: coupleSpaceStore,
      initialFocusMode: initialFocusMode,
      commitLibraryRewrite: commitLibraryRewrite,
      referenceGuard: referenceGuard,
      fileDeleter: fileDeleter,
      enablePhysicalDeletion: enablePhysicalDeletion,
      fileSizeOverrides: fileSizeOverrides,
    ),
  );
}

enum _SlimTab {
  duplicates('重复原图'),
  albums('相册占用'),
  largest('最大 50 文件');

  const _SlimTab(this.label);

  final String label;
}

/// N-33 空间瘦身管家主体视图（完全重复原图合并 + 相册占用排行 + 最大 50 文件）。
class SettingsStorageSlimSheet extends StatefulWidget {
  const SettingsStorageSlimSheet({
    super.key,
    required this.theme,
    required this.libraryStore,
    required this.interactionStore,
    this.ritualsStore,
    this.coupleSpaceStore,
    this.initialFocusMode = StorageSlimFocusMode.allPhotos,
    this.commitLibraryRewrite,
    this.referenceGuard,
    this.fileDeleter,
    this.enablePhysicalDeletion = true,
    this.fileSizeOverrides,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final RitualsStore? ritualsStore;
  final CoupleSpaceStore? coupleSpaceStore;
  final StorageSlimFocusMode initialFocusMode;
  final DuplicateLibraryCommitCallback? commitLibraryRewrite;
  final DuplicateMediaReferenceGuard? referenceGuard;
  final LocalMediaFileDeleter? fileDeleter;
  final bool enablePhysicalDeletion;
  final Map<String, int>? fileSizeOverrides;

  @override
  State<SettingsStorageSlimSheet> createState() =>
      _SettingsStorageSlimSheetState();
}

class _SettingsStorageSlimSheetState extends State<SettingsStorageSlimSheet> {
  _SlimTab _activeTab = _SlimTab.duplicates;
  late StorageSlimFocusMode _focusMode;
  StorageSlimAnalysisSnapshot? _snapshot;
  bool _loading = true;
  bool _merging = false;
  int _mergeDone = 0;
  int _mergeTotal = 0;
  String? _errorText;
  int _analysisEpoch = 0;
  late Set<String> _hiddenPhotoIds;

  @override
  void initState() {
    super.initState();
    _focusMode = widget.initialFocusMode;
    _hiddenPhotoIds = widget.libraryStore.hiddenSearchIds;
    widget.libraryStore.addListener(_onVisibilityChanged);
    unawaited(_refreshAnalysis());
  }

  @override
  void didUpdateWidget(covariant SettingsStorageSlimSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.libraryStore != widget.libraryStore) {
      oldWidget.libraryStore.removeListener(_onVisibilityChanged);
      _hiddenPhotoIds = widget.libraryStore.hiddenSearchIds;
      widget.libraryStore.addListener(_onVisibilityChanged);
      unawaited(_refreshAnalysis());
    }
  }

  @override
  void dispose() {
    widget.libraryStore.removeListener(_onVisibilityChanged);
    super.dispose();
  }

  void _onVisibilityChanged() {
    final next = widget.libraryStore.hiddenSearchIds;
    if (next.length == _hiddenPhotoIds.length && next.containsAll(_hiddenPhotoIds)) return;
    _hiddenPhotoIds = next;
    _analysisEpoch++;
    if (!mounted) return;
    setState(() => _snapshot = null);
    if (!_merging) unawaited(_refreshAnalysis());
  }

  Future<void> _refreshAnalysis() async {
    final epoch = ++_analysisEpoch;
    if (mounted) {
      setState(() {
        _loading = true;
        _snapshot = null;
        _errorText = null;
      });
    }
    try {
      final result = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
        coupleSpaceStore: widget.coupleSpaceStore,
        fileSizeOverrides: widget.fileSizeOverrides,
      );
      if (!mounted || epoch != _analysisEpoch) return;
      setState(() {
        _snapshot = result;
        _loading = false;
        // 从实况行进入且无实况重复组但有最大实况排行时，自动贴心展示最大文件榜。
        if (_focusMode == StorageSlimFocusMode.motionOnly &&
            result.duplicateGroupsForFocus(_focusMode).isEmpty &&
            result.largestMotionFiles.isNotEmpty &&
            _activeTab == _SlimTab.duplicates) {
          _activeTab = _SlimTab.largest;
        }
      });
    } catch (_) {
      if (!mounted || epoch != _analysisEpoch) return;
      setState(() {
        _loading = false;
        _errorText = '空间统计暂时不可用，请稍后重试';
      });
    }
  }

  Future<bool> _confirmMergeDialog({
    required int groupCount,
    required int redundantFiles,
    required int reclaimableBytes,
  }) async {
    final theme = widget.theme;
    final sizeLabel = LibraryMaintenanceHelper.formatBytes(reclaimableBytes);
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (dCtx) {
        return GalleryActionDialog(
          key: const Key('storage_slim_merge_confirm_dialog'),
          theme: theme,
          title: Text(
            groupCount == 1 ? '合并这组重复原图？' : '一键合并全部 $groupCount 组重复原图？',
            style: ThemeTypography.titleStyle(
              color: theme.textPrimary,
              fontSize: 16.5,
            ),
          ),
          content: Text(
            '保留所有相册中的照片关系，无损合并红心、悄悄话与留声。'
            '系统会先确认保存落盘并复查全部引用，确认无其他引用后才安全清理'
            '${redundantFiles > 0 ? ' $redundantFiles 个多余副本（预计释放 $sizeLabel）' : '同册冗余记录'}。',
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.textSecondary,
              fontSize: 13.0,
              height: 1.5,
            ),
          ),
          actions: GalleryModalActionRow(
            theme: theme,
            secondaryLabel: '取消',
            primaryLabel: '确认合并',
            primaryKey: const Key('storage_slim_merge_confirm_btn'),
            onSecondary: () => Navigator.of(dCtx).pop(false),
            onPrimary: () => Navigator.of(dCtx).pop(true),
          ),
        );
      },
    );
    return result == true;
  }

  Future<void> _executeMerge(List<DuplicatePhotoGroup> groups) async {
    if (_merging || groups.isEmpty) return;
    final commitCallback = widget.commitLibraryRewrite;
    if (commitCallback == null) {
      GlassToast.show(
        context,
        '引用保护校验准备中，暂未启用多余副本删除',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
      return;
    }

    final redundantCount = groups.fold<int>(
      0,
      (sum, g) => sum + g.redundantFileCount,
    );
    final reclaimable = groups.fold<int>(
      0,
      (sum, g) => sum + g.reclaimableBytes,
    );

    final confirmed = await _confirmMergeDialog(
      groupCount: groups.length,
      redundantFiles: redundantCount,
      reclaimableBytes: reclaimable,
    );
    if (!confirmed || !mounted) return;

    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _merging = true;
      _mergeDone = 0;
      _mergeTotal = groups.length;
    });

    try {
      final result = await DuplicatePhotoMergeService.instance.mergeGroups(
        groups: groups,
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
        commitLibraryRewrite: commitCallback,
        ritualsStore: widget.ritualsStore,
        coupleSpaceStore: widget.coupleSpaceStore,
        referenceGuard: widget.referenceGuard,
        fileDeleter: widget.fileDeleter,
        enablePhysicalDeletion: widget.enablePhysicalDeletion,
        onProgress: (done, total) {
          if (!mounted) return;
          setState(() {
            _mergeDone = done;
            _mergeTotal = total;
          });
        },
      );
      if (!mounted) return;
      await _refreshAnalysis();
      if (!mounted) return;
      final toastText = buildDuplicateMergeToastMessage(result);
      final toastIcon = (result.mergedGroupCount == 0 &&
              (result.abortedDriftCount > 0 ||
                  result.skippedMotionConflictCount > 0 ||
                  result.skippedInvalidCanonicalCount > 0))
          ? Icons.info_outline_rounded
          : Icons.check_circle_outline_rounded;
      GlassToast.show(
        context,
        toastText,
        theme: widget.theme,
        icon: toastIcon,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '合并未完成，原图与互动均未丢失，可稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() {
          _merging = false;
          _mergeDone = 0;
          _mergeTotal = 0;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final snapshot = _snapshot;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 2.0);
    final mediaSize = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final maxBodyHeight = (mediaSize.height * 0.72).clamp(280.0, 580.0);

    final visibleGroups = snapshot?.duplicateGroupsForFocus(_focusMode) ??
        const <DuplicatePhotoGroup>[];
    final visibleAlbums = snapshot?.albumRankings ?? const <AlbumStorageUsage>[];
    final visibleLargest = snapshot?.largestFilesForFocus(_focusMode) ??
        const <LargeMediaFileEntry>[];

    return SizedBox(
      height: maxBodyHeight,
      child: CustomScrollView(
        key: Key('storage_slim_scroll_${_activeTab.name}'),
        slivers: <Widget>[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            sliver: SliverToBoxAdapter(
              child: _buildHeaderSummary(
                theme: theme,
                snapshot: snapshot,
                visibleGroups: visibleGroups,
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            sliver: SliverToBoxAdapter(
              child: _buildTabRow(
                theme: theme,
                duplicateCount: visibleGroups.length,
                albumCount: visibleAlbums.length,
                largestCount: visibleLargest.length,
              ),
            ),
          ),
          if (_activeTab != _SlimTab.duplicates &&
              (snapshot?.totalEstimatedMediaBytes ?? 0) > 0)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Text(
                  '部分未实测项按估值计入（标“约”）',
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 11.8,
                  ),
                ),
              ),
            ),
          if (_loading)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Text(
                  '正在统计公开图库空间…',
                  key: const Key('storage_slim_loading'),
                  style: ThemeTypography.editorialCaptionStyle(
                    color: theme.textSecondary,
                    fontSize: 13.0,
                  ),
                ),
              ),
            )
          else if (_errorText != null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Text(
                  _errorText!,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: theme.textSecondary,
                    fontSize: 13.0,
                  ),
                ),
              ),
            )
          else
            _buildActiveSliverContent(
              theme: theme,
              textScale: textScale,
              screenWidth: mediaSize.width,
              dpr: dpr,
              groups: visibleGroups,
              albums: visibleAlbums,
              largest: visibleLargest,
            ),
        ],
      ),
    );
  }

  Widget _buildHeaderSummary({
    required AdaptivePhotoTheme theme,
    required StorageSlimAnalysisSnapshot? snapshot,
    required List<DuplicatePhotoGroup> visibleGroups,
  }) {
    final visibleReclaimable = visibleGroups.fold<int>(
      0,
      (sum, g) => sum + g.reclaimableBytes,
    );
    final totalMediaText = snapshot == null
        ? '--'
        : LibraryMaintenanceHelper.formatBytes(snapshot.totalVisibleMediaBytes);
    final reclaimableText = LibraryMaintenanceHelper.formatBytes(
      visibleReclaimable,
    );

    return OpticalSurfaceCard(
      key: const Key('storage_slim_summary_card'),
      theme: theme,
      borderRadius: 16,
      compact: true,
      suppressShadow: true,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Wrap(
            spacing: 10,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                snapshot == null
                    ? '公开图库统计中'
                    : '公开 ${snapshot.totalScannedPhotos} 张 · 实占 $totalMediaText',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: theme.textPrimary,
                  fontSize: 12.6,
                  fontWeight: FontWeight.w500,
                ),
              ),
              SpringPressable(
                key: const Key('storage_slim_focus_toggle'),
                onTap: _merging
                    ? null
                    : () {
                        V3HapticsBridge.trigger('light_tap');
                        setState(() {
                          _focusMode =
                              _focusMode == StorageSlimFocusMode.motionOnly
                                  ? StorageSlimFocusMode.allPhotos
                                  : StorageSlimFocusMode.motionOnly;
                        });
                      },
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: _focusMode == StorageSlimFocusMode.motionOnly
                        ? theme.accent.withValues(
                            alpha: theme.isLight ? 0.14 : 0.24,
                          )
                        : theme.surfaceSecondary,
                  ),
                  child: Text(
                    _focusMode == StorageSlimFocusMode.motionOnly
                        ? '仅实况'
                        : '原图与实况',
                    style: ThemeTypography.metaStyle(
                      color: _focusMode == StorageSlimFocusMode.motionOnly
                          ? theme.accent
                          : theme.textSecondary,
                      fontSize: 11.2,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (visibleGroups.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text(
                  _merging
                      ? '正在安全合并 $_mergeDone / $_mergeTotal 组…'
                      : '发现 ${visibleGroups.length} 组完全重复 · 预计可释放 $reclaimableText',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: theme.textSecondary,
                    fontSize: 11.8,
                  ),
                ),
                SpringPressable(
                  key: const Key('storage_slim_merge_all_btn'),
                  onTap: _merging ? null : () => _executeMerge(visibleGroups),
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: theme.accent.withValues(
                        alpha: theme.isLight ? 0.14 : 0.24,
                      ),
                    ),
                    child: Text(
                      _merging ? '合并中…' : '一键合并去重',
                      style: ThemeTypography.metaStyle(
                        color: theme.accent,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTabRow({
    required AdaptivePhotoTheme theme,
    required int duplicateCount,
    required int albumCount,
    required int largestCount,
  }) {
    final counts = <_SlimTab, int>{
      _SlimTab.duplicates: duplicateCount,
      _SlimTab.albums: albumCount,
      _SlimTab.largest: largestCount,
    };

    return Wrap(
      key: const Key('storage_slim_tab_row'),
      spacing: 8,
      runSpacing: 6,
      children: _SlimTab.values
          .map((tab) {
            final selected = tab == _activeTab;
            return SpringPressable(
              key: Key('storage_slim_tab_${tab.name}'),
              onTap: () {
                if (selected) return;
                V3HapticsBridge.trigger('light_tap');
                setState(() => _activeTab = tab);
              },
              borderRadius: 999,
              rippleColor: theme.accent,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: selected
                      ? theme.accent.withValues(
                          alpha: theme.isLight ? 0.14 : 0.26,
                        )
                      : theme.cardSurfaceBg,
                  border: Border.all(
                    color: selected
                        ? theme.accent.withValues(alpha: 0.4)
                        : theme.cardBorderColor,
                    width: 0.7,
                  ),
                ),
                child: Text(
                  '${tab.label} (${counts[tab]})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: selected ? theme.accent : theme.textSecondary,
                    fontSize: 11.8,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
            );
          })
          .toList(growable: false),
    );
  }

  Widget _buildActiveSliverContent({
    required AdaptivePhotoTheme theme,
    required double textScale,
    required double screenWidth,
    required double dpr,
    required List<DuplicatePhotoGroup> groups,
    required List<AlbumStorageUsage> albums,
    required List<LargeMediaFileEntry> largest,
  }) {
    switch (_activeTab) {
      case _SlimTab.duplicates:
        if (groups.isEmpty) {
          return SliverFillRemaining(
            hasScrollBody: false,
            child: _buildEmptyHint(
              theme: theme,
              key: const Key('storage_slim_duplicates_empty'),
              message: _focusMode == StorageSlimFocusMode.motionOnly
                  ? '公开实况中未发现完全重复副本'
                  : '公开图库中未发现完全重复原图',
            ),
          );
        }
        final itemExtent = (92.0 * textScale).clamp(92.0, 152.0);
        return SliverPadding(
          key: const Key('storage_slim_duplicates_list'),
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          sliver: SliverFixedExtentList(
            itemExtent: itemExtent,
            delegate: SliverChildBuilderDelegate(
              (ctx, index) => _buildDuplicateGroupRow(
                theme: theme,
                group: groups[index],
                index: index,
                screenWidth: screenWidth,
                dpr: dpr,
              ),
              childCount: groups.length,
            ),
          ),
        );

      case _SlimTab.albums:
        if (albums.isEmpty) {
          return SliverFillRemaining(
            hasScrollBody: false,
            child: _buildEmptyHint(
              theme: theme,
              key: const Key('storage_slim_albums_empty'),
              message: '暂无公开相册占用记录',
            ),
          );
        }
        final itemExtent = (76.0 * textScale).clamp(76.0, 130.0);
        return SliverPadding(
          key: const Key('storage_slim_albums_list'),
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          sliver: SliverFixedExtentList(
            itemExtent: itemExtent,
            delegate: SliverChildBuilderDelegate(
              (ctx, index) => _buildAlbumUsageRow(
                theme: theme,
                usage: albums[index],
                rank: index + 1,
              ),
              childCount: albums.length,
            ),
          ),
        );

      case _SlimTab.largest:
        if (largest.isEmpty) {
          return SliverFillRemaining(
            hasScrollBody: false,
            child: _buildEmptyHint(
              theme: theme,
              key: const Key('storage_slim_largest_empty'),
              message: _focusMode == StorageSlimFocusMode.motionOnly
                  ? '暂无公开实况大文件'
                  : '暂无公开大文件记录',
            ),
          );
        }
        final itemExtent = (80.0 * textScale).clamp(80.0, 136.0);
        return SliverPadding(
          key: const Key('storage_slim_largest_list'),
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          sliver: SliverFixedExtentList(
            itemExtent: itemExtent,
            delegate: SliverChildBuilderDelegate(
              (ctx, index) => _buildLargeFileRow(
                theme: theme,
                entry: largest[index],
                rank: index + 1,
                screenWidth: screenWidth,
                dpr: dpr,
              ),
              childCount: largest.length,
            ),
          ),
        );
    }
  }

  Widget _buildEmptyHint({
    required AdaptivePhotoTheme theme,
    required Key key,
    required String message,
  }) {
    return Center(
      key: key,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          message,
          textAlign: TextAlign.center,
          style: ThemeTypography.editorialCaptionStyle(
            color: theme.textSecondary,
            fontSize: 13.0,
          ),
        ),
      ),
    );
  }

  Widget _buildMicroThumbnail({
    required AdaptivePhotoTheme theme,
    required String assetPath,
    required String? sha256,
    required bool isMotion,
    required double screenWidth,
    required double dpr,
  }) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 50,
        height: 50,
        color: theme.surfaceSecondary,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Image(
              image: PhotoImageProviders.scrubMicroTile(
                assetPath,
                logicalScreenWidth: screenWidth,
                devicePixelRatio: dpr,
                sha256: sha256,
              ),
              fit: BoxFit.cover,
              filterQuality: FilterQuality.low,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => Icon(
                Icons.photo_outlined,
                size: 20,
                color: theme.textSecondary.withValues(alpha: 0.6),
              ),
            ),
            if (isMotion)
              Positioned(
                right: 3,
                bottom: 3,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(4),
                    color: Colors.black.withValues(alpha: 0.58),
                  ),
                  child: const Text(
                    'LIVE',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 8.5,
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

  Widget _buildDuplicateGroupRow({
    required AdaptivePhotoTheme theme,
    required DuplicatePhotoGroup group,
    required int index,
    required double screenWidth,
    required double dpr,
  }) {
    final albumSummary = group.albumTitles.length <= 2
        ? group.albumTitles.join(' · ')
        : '${group.albumTitles.take(2).join(' · ')} 等 ${group.albumCount} 册';
    final reclaimText = LibraryMaintenanceHelper.formatBytes(
      group.reclaimableBytes,
    );
    final title = group.canonicalItem.caption.trim().isNotEmpty
        ? group.canonicalItem.caption.trim()
        : (group.canonicalItem.dateLabel.isNotEmpty
            ? '${group.canonicalItem.dateLabel} 重复原图'
            : '完全重复原图');

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        key: Key('storage_slim_dup_group_$index'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: theme.cardSurfaceBg,
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: Row(
          children: <Widget>[
            _buildMicroThumbnail(
              theme: theme,
              assetPath: group.canonicalItem.assetPath,
              sha256: group.sha256,
              isMotion: group.hasMotion,
              screenWidth: screenWidth,
              dpr: dpr,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: 13.0,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${group.itemCount} 份 · $albumSummary',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: theme.textSecondary,
                      fontSize: 11.4,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    group.reclaimableBytes > 0
                        ? '可省 $reclaimText · 保留册关系与互动'
                        : '同册冗余 ${group.sameAlbumDuplicateCount} 项 · 合并互动',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.monoMetaStyle(
                      color: theme.accent,
                      fontSize: 10.8,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            SpringPressable(
              key: Key('storage_slim_merge_group_$index'),
              onTap: _merging ? null : () => _executeMerge(<DuplicatePhotoGroup>[group]),
              borderRadius: 999,
              rippleColor: theme.accent,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: theme.accent.withValues(
                    alpha: theme.isLight ? 0.12 : 0.22,
                  ),
                ),
                child: Text(
                  '合并',
                  style: ThemeTypography.metaStyle(
                    color: theme.accent,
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

  Widget _buildAlbumUsageRow({
    required AdaptivePhotoTheme theme,
    required AlbumStorageUsage usage,
    required int rank,
  }) {
    final totalText = LibraryMaintenanceHelper.formatBytes(usage.totalBytes);
    final percentText = '${(usage.ratio * 100).round()}%';

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        key: Key('storage_slim_album_rank_$rank'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: theme.cardSurfaceBg,
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                SizedBox(
                  width: 22,
                  child: Text(
                    '$rank',
                    style: ThemeTypography.monoMetaStyle(
                      color: rank <= 3 ? theme.accent : theme.textSecondary,
                      fontSize: 12.0,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    usage.albumTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: 13.0,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  usage.estimatedBytes > 0 ? '约 $totalText' : totalText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.monoMetaStyle(
                    color: theme.textPrimary,
                    fontSize: 12.2,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            Row(
              children: <Widget>[
                const SizedBox(width: 22),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      height: 4,
                      color: theme.surfaceSecondary,
                      child: FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: usage.ratio.clamp(0.03, 1.0),
                        child: Container(color: theme.accent),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${usage.photoCount} 张${usage.motionCount > 0 ? ' · ${usage.motionCount} 实况' : ''} · $percentText',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: theme.textSecondary,
                    fontSize: 10.8,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLargeFileRow({
    required AdaptivePhotoTheme theme,
    required LargeMediaFileEntry entry,
    required int rank,
    required double screenWidth,
    required double dpr,
  }) {
    final totalText = LibraryMaintenanceHelper.formatBytes(entry.totalBytes);
    final title = entry.caption.trim().isNotEmpty
        ? entry.caption.trim()
        : (entry.dateLabel.isNotEmpty ? entry.dateLabel : entry.albumTitle);
    final refSuffix = entry.referencedAlbumCount > 1
        ? '${entry.albumTitle} 等 ${entry.referencedAlbumCount} 册'
        : entry.albumTitle;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        key: Key('storage_slim_large_file_$rank'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: theme.cardSurfaceBg,
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 24,
              child: Text(
                '#$rank',
                style: ThemeTypography.monoMetaStyle(
                  color: rank <= 3 ? theme.accent : theme.textSecondary,
                  fontSize: 11.2,
                ),
              ),
            ),
            _buildMicroThumbnail(
              theme: theme,
              assetPath: entry.assetPath,
              sha256: entry.sha256,
              isMotion: entry.isMotion,
              screenWidth: screenWidth,
              dpr: dpr,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: 12.8,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    refSuffix,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: theme.textSecondary,
                      fontSize: 11.2,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              entry.isEstimatedSize ? '约 $totalText' : totalText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.monoMetaStyle(
                color: theme.textPrimary,
                fontSize: 12.0,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
