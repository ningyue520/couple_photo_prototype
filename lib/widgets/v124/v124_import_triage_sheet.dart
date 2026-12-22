import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../models/couple_space_model.dart';
import '../../pages/local_media_picker_page.dart';
import '../../services/album_library_store.dart';
import '../../services/background_import_coordinator.dart';
import '../../services/guest_showcase_lock_controller.dart';
import '../../services/import_report_history_store.dart';
import '../../services/import_triage_store.dart';
import '../../services/sync/couple_library_bridge.dart';
import '../../services/sync/couple_space_store.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../gallery_modal_sheet.dart';
import '../album_action_sheets.dart';
import '../glass_toast.dart';
import '../spring_pressable.dart';
import 'v124_import_triage_panel.dart';

/// 呼出 A5 正式「导入报告与待整理」弹层（消费真实 BackgroundImportCoordinator 与 ImportTriageStore）。
Future<void> showV124ImportTriageSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  CoupleSpaceStore? coupleSpaceStore,
  CoupleLibraryBridge? bridge,
  BackgroundImportCoordinator? coordinator,
  ImportTriageStore? triageStore,
  ImportReportHistoryStore? historyStore,
  VoidCallback? onReselectExpiredSources,
}) {
  return showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    sheetKey: const Key('v124_import_triage_sheet'),
    title: '导入报告与最近整理',
    subtitle: '仅处理上线后本机成功导入的照片 · 随时退出下次继续',
    showCloseButton: true,
    maxHeightFactor: 0.88,
    builder: (_) => V124ImportTriageSheetBody(
      theme: theme,
      libraryStore: libraryStore,
      coupleSpaceStore: coupleSpaceStore,
      bridge: bridge,
      coordinator: coordinator ?? BackgroundImportCoordinator.instance,
      triageStore: triageStore ?? ImportTriageStore.instance,
      historyStore: historyStore ?? ImportReportHistoryStore.instance,
      onReselectExpiredSources: onReselectExpiredSources,
    ),
  );
}

/// A5 正式业务主体视图（无任何固定假数据，严守 P1-02 范围一致性与 P1-03 失败/可重试分离）。
class V124ImportTriageSheetBody extends StatefulWidget {
  const V124ImportTriageSheetBody({
    super.key,
    required this.theme,
    required this.libraryStore,
    this.coupleSpaceStore,
    this.bridge,
    required this.coordinator,
    required this.triageStore,
    this.historyStore,
    this.onReselectExpiredSources,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final CoupleSpaceStore? coupleSpaceStore;
  final CoupleLibraryBridge? bridge;
  final BackgroundImportCoordinator coordinator;
  final ImportTriageStore triageStore;
  final ImportReportHistoryStore? historyStore;
  final VoidCallback? onReselectExpiredSources;

  @override
  State<V124ImportTriageSheetBody> createState() =>
      _V124ImportTriageSheetBodyState();
}

class _V124ImportTriageSheetBodyState extends State<V124ImportTriageSheetBody> {
  ImportReportHistoryStore get _history =>
      widget.historyStore ?? ImportReportHistoryStore.instance;
  bool _loadingBatches = true;
  bool _loadFailed = false;
  bool _mutating = false;
  bool _onlyLiveFilter = false;
  bool _onlyVisibleAssignMode = true;
  int _loadEpoch = 0;
  String? _selectedReportId;

  List<ImportTriageBatch> _batches = const <ImportTriageBatch>[];
  final Set<String> _selectedPhotoIds = <String>{};
  String? _selectedTargetAlbumId;
  String? _lastMarkedBatchId;
  List<String> _lastMarkedPhotoIds = const <String>[];

  Set<String> get _knownImports =>
      _history.reports.expand((r) => r.importedPhotoIds).toSet();

  Set<String>? _reportScope(String id) {
    final report = _selectedHistoryReport;
    return report?.batchId == id ? report!.importedPhotoIds : null;
  }

  void _selectReport(String id) {
    if (_mutating) return;
    setState(() {
      _selectedReportId = id;
      _selectedPhotoIds.clear();
      _selectedTargetAlbumId = null;
      _lastMarkedBatchId = null;
      _lastMarkedPhotoIds = const [];
    });
  }

  ImportTriageBatch? _latestPendingBatch(
    List<ImportTriageBatch> batches, {
    List<ImportReport>? visibleReports,
  }) {
    final report = _selectHistoryReport(visibleReports ?? _visibleHistoryReports);
    if (report != null) {
      final ids = report.importedPhotoIds;
      return ImportTriageBatch(
        id: report.batchId,
        createdAtMs: report.createdAtMs,
        pendingPhotoIds: batches
            .expand((b) => b.pendingPhotoIds)
            .where(ids.contains)
            .toSet()
            .toList(),
        completedPhotoIds: batches
            .expand((b) => b.completedPhotoIds)
            .where(ids.contains)
            .toSet()
            .toList(),
      );
    }
    if (_selectedReportId == '') {
      final known = _knownImports;
      batches = batches
          .where((batch) => !batch.pendingPhotoIds.any(known.contains))
          .toList();
    }
    for (final batch in batches.reversed) {
      if (batch.pendingPhotoIds.isNotEmpty) return batch;
    }
    return batches.isEmpty ? null : batches.last;
  }

  @override
  void initState() {
    super.initState();
    widget.libraryStore.addListener(_onStoresChanged);
    widget.coupleSpaceStore?.addListener(_onStoresChanged);
    widget.coordinator.stateListenable.addListener(_onCoordinatorChanged);
    GuestShowcaseLockController.instance.addListener(_onGuestLockChanged);
    _history.addListener(_onHistoryChanged);
    unawaited(_history.load());
    unawaited(_reloadBatches());
  }

  @override
  void didUpdateWidget(covariant V124ImportTriageSheetBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.libraryStore, widget.libraryStore)) {
      oldWidget.libraryStore.removeListener(_onStoresChanged);
      widget.libraryStore.addListener(_onStoresChanged);
    }
    if (!identical(oldWidget.coupleSpaceStore, widget.coupleSpaceStore)) {
      oldWidget.coupleSpaceStore?.removeListener(_onStoresChanged);
      widget.coupleSpaceStore?.addListener(_onStoresChanged);
    }
    if (!identical(oldWidget.coordinator, widget.coordinator)) {
      oldWidget.coordinator.stateListenable.removeListener(
        _onCoordinatorChanged,
      );
      widget.coordinator.stateListenable.addListener(_onCoordinatorChanged);
    }
    final oldHistory =
        oldWidget.historyStore ?? ImportReportHistoryStore.instance;
    if (!identical(oldHistory, _history)) {
      oldHistory.removeListener(_onHistoryChanged);
      _history.addListener(_onHistoryChanged);
      unawaited(_history.load());
    }
  }

  @override
  void dispose() {
    _loadEpoch++;
    widget.libraryStore.removeListener(_onStoresChanged);
    widget.coupleSpaceStore?.removeListener(_onStoresChanged);
    widget.coordinator.stateListenable.removeListener(_onCoordinatorChanged);
    GuestShowcaseLockController.instance.removeListener(_onGuestLockChanged);
    _history.removeListener(_onHistoryChanged);
    super.dispose();
  }

  void _onStoresChanged() {
    if (!mounted) return;
    unawaited(_reloadBatches());
  }

  void _onHistoryChanged() {
    if (mounted && !GuestShowcaseLockController.instance.locked) {
      setState(() {});
    }
  }

  void _onGuestLockChanged() {
    if (!mounted) return;
    _loadEpoch++;
    setState(() {
      _selectedPhotoIds.clear();
      _selectedTargetAlbumId = null;
      _lastMarkedBatchId = null;
      _lastMarkedPhotoIds = const <String>[];
      _batches = const <ImportTriageBatch>[];
    });
    if (!GuestShowcaseLockController.instance.locked) {
      unawaited(_history.load());
      unawaited(_reloadBatches());
    }
  }

  void _onCoordinatorChanged() {
    if (!mounted) return;
    setState(() {});
    if (!widget.coordinator.state.isActive) {
      unawaited(_reloadBatches());
    }
  }

  /// 实时授权与公开图库可见性校验（排除回收站、暗室、隐藏、失效路径与冻结库）。
  bool _canViewPhotoId(
    String photoId, {
    Map<String, LibraryPhotoEntry>? entriesById,
    Set<String>? trashedIds,
  }) {
    if (GuestShowcaseLockController.instance.locked) return false;
    final library = widget.libraryStore;
    if (!library.isLoaded || library.loadFailed || library.isStorageFrozen) {
      return false;
    }
    final trash = trashedIds ?? library.trashItems
        .expand((item) => item.allPhotos)
        .map((p) => p.id)
        .toSet();
    if (trash.contains(photoId)) return false;

    final space = widget.coupleSpaceStore;
    if (space != null &&
        (space.isCurrentDeviceRevoked || space.isAuthorizationUnverified)) {
      return false;
    }

    final entry = entriesById == null
        ? _findPublicEntryById(photoId)
        : entriesById[photoId];
    if (entry == null) return false;
    final photo = entry.photo;
    if (!library.isSearchablePhoto(photo) ||
        !LibraryQuerySelector.isPublicSafeAssetPath(photo.assetPath)) {
      return false;
    }
    if (space != null) {
      final canonical = space.mergeEngine.resolveCanonicalPhotoId(photo.id);
      final record = space.mergeEngine.photoForMedia(canonical);
      if (record != null &&
          (record.isTrashed ||
              record.layer == SpaceIsolationLayer.surpriseDraft ||
              space.mergeEngine
                      .albumForMedia(record.albumId)
                      ?.isSealedSurprise ==
                  true ||
              !record.isVisibleTo(space.myMemberId))) {
        return false;
      }
    }
    return true;
  }

  LibraryPhotoEntry? _findPublicEntryById(String photoId) {
    for (final entry in widget.libraryStore.orderedPhotoEntries) {
      if (entry.photo.id == photoId) return entry;
    }
    return null;
  }

  Map<String, LibraryPhotoEntry> _publicEntryIndex() {
    final entries = <String, LibraryPhotoEntry>{};
    for (final entry in widget.libraryStore.orderedPhotoEntries) {
      entries.putIfAbsent(entry.photo.id, () => entry);
    }
    return entries;
  }

  Future<void> _reloadBatches() async {
    if (GuestShowcaseLockController.instance.locked) return;
    final epoch = ++_loadEpoch;
    if (mounted) {
      setState(() {
        _loadingBatches = true;
        _loadFailed = false;
      });
    }
    try {
      Map<String, LibraryPhotoEntry>? entries;
      Set<String>? trash;
      final list = await widget.triageStore.visibleBatches((id) {
        entries ??= _publicEntryIndex();
        trash ??= widget.libraryStore.trashItems
            .expand((item) => item.allPhotos)
            .map((photo) => photo.id)
            .toSet();
        return _canViewPhotoId(id, entriesById: entries, trashedIds: trash);
      });
      if (!mounted ||
          epoch != _loadEpoch ||
          GuestShowcaseLockController.instance.locked) {
        return;
      }
      final activeBatch = _latestPendingBatch(list);
      final validPendingIds = activeBatch == null
          ? const <String>{}
          : activeBatch.pendingPhotoIds.toSet();
      setState(() {
        _batches = list;
        _loadingBatches = false;
        _loadFailed = false;
        _selectedPhotoIds.retainAll(validPendingIds);
        if (_selectedTargetAlbumId != null &&
            widget.libraryStore.albumById(_selectedTargetAlbumId!) == null) {
          _selectedTargetAlbumId = null;
        }
      });
    } catch (_) {
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _loadingBatches = false;
        _loadFailed = true;
        _batches = const <ImportTriageBatch>[];
        _selectedPhotoIds.clear();
      });
    }
  }

  bool _isSharedAlbum(String albumId) {
    final space = widget.coupleSpaceStore;
    if (space == null || !space.isPaired) return false;
    return widget.bridge?.layerForAlbum(albumId) == SpaceIsolationLayer.shared;
  }

  bool _hasSharedMoveAuthorization(String targetAlbumId) {
    final space = widget.coupleSpaceStore;
    if (space != null &&
        (!space.isLoaded ||
            space.loadFailed ||
            space.isStorageFrozen ||
            space.isCurrentDeviceRevoked ||
            space.isAuthorizationUnverified)) {
      return false;
    }
    if (space == null || !space.isPaired) {
      return widget.bridge?.coupleSpaceStore.isPaired != true;
    }
    final bridge = widget.bridge;
    if (bridge == null ||
        !identical(bridge.coupleSpaceStore, space) ||
        !identical(bridge.libraryStore, widget.libraryStore)) {
      return false;
    }
    return switch (bridge.layerForAlbum(targetAlbumId)) {
      SpaceIsolationLayer.personal => true,
      SpaceIsolationLayer.shared => space.space.partner != null,
      SpaceIsolationLayer.surpriseDraft => false,
    };
  }

  Future<void> _reselectSources() async {
    if (GuestShowcaseLockController.instance.locked) return;
    final summary = widget.coordinator.state.lastSummary;
    final result = await showLocalMediaPickerPage(
      context,
      theme: widget.theme,
      libraryStore: widget.libraryStore,
      initialAlbumId:
          _selectedHistoryReport?.targetAlbumId ?? summary?.targetAlbumId,
      enableBackgroundImport: true,
      importCoordinator: widget.coordinator,
      parentBatchId: _selectedHistoryReport?.batchId ?? summary?.taskId,
    );
    if (!mounted ||
        GuestShowcaseLockController.instance.locked ||
        result == null ||
        result.queuedInBackground ||
        result.records.isEmpty) {
      return;
    }
    if (widget.libraryStore.albumById(result.targetAlbumId) == null) {
      GlassToast.show(
        context,
        '目标相册已移除，请重新选择相册',
        theme: widget.theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    if (!widget.libraryStore.isLoaded ||
        widget.libraryStore.loadFailed ||
        widget.libraryStore.isStorageFrozen) {
      GlassToast.show(
        context,
        '当前图库正在备份或不可写，已保留原始导入记录，请稍后重试',
        theme: widget.theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    try {
      await widget.libraryStore.addPhotosToAlbum(
        result.targetAlbumId,
        result.records,
      );
      await widget.libraryStore.flushChanges();
      if (!widget.libraryStore.isLoaded ||
          widget.libraryStore.loadFailed ||
          widget.libraryStore.isStorageFrozen ||
          widget.libraryStore.hasUnpersistedChanges) {
        throw StateError('Imported photos were not durably saved');
      }
      final targetAlbum = widget.libraryStore.albumById(result.targetAlbumId);
      final importedPaths = result.records.map((r) => r.path).toSet();
      final attachedIds = <String>{
        if (targetAlbum != null &&
            widget.libraryStore.isLoaded &&
            !widget.libraryStore.isStorageFrozen &&
            !widget.libraryStore.hasUnpersistedChanges)
          for (final photo in targetAlbum.photos)
            if (importedPaths.contains(photo.assetPath)) photo.id,
      };
      if (attachedIds.isNotEmpty) {
        final batchId = 'reselect_${DateTime.now().microsecondsSinceEpoch}';
        await widget.triageStore.recordBatch(
          id: batchId,
          createdAtMs: DateTime.now().millisecondsSinceEpoch,
          photoIds: attachedIds,
        );
      }
      if (mounted) {
        await saveImportedPhotos(
          context,
          widget.libraryStore,
          result.records,
          theme: widget.theme,
        );
        if (mounted) {
          await _reloadBatches();
        }
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '重新选择的照片导入失败，请稍后重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
        await _reloadBatches();
      }
    }
  }

  int _countNewlySharedPhotos(List<String> photoIds, String targetAlbumId) {
    if (!_isSharedAlbum(targetAlbumId)) return 0;
    final space = widget.coupleSpaceStore;
    if (space == null || !space.isPaired) return photoIds.length;
    final partnerId = space.space.partner?.memberId ?? '';
    var newlyShared = 0;
    for (final id in photoIds) {
      final canonical = space.mergeEngine.resolveCanonicalPhotoId(id);
      final rec = space.mergeEngine.photoForMedia(canonical);
      final alreadyVisibleToPartner =
          rec != null &&
          rec.layer == SpaceIsolationLayer.shared &&
          partnerId.isNotEmpty &&
          rec.isVisibleTo(partnerId);
      if (!alreadyVisibleToPartner) {
        newlyShared++;
      }
    }
    return newlyShared;
  }

  Future<bool> _handleRetryFailedTask(String taskId) async {
    if (GuestShowcaseLockController.instance.locked) return false;
    if (_history.reports.isNotEmpty &&
        !_visibleHistoryReports.any((report) => report.batchId == taskId)) {
      return false;
    }
    final newId = widget.coordinator.retryFailed(
      taskId,
      libraryStore: widget.libraryStore,
      onCompleted: (summary) {
        if (!mounted) return;
        unawaited(_reloadBatches());
      },
    );
    if (!mounted) return newId != null;
    if (newId == null) {
      GlassToast.show(
        context,
        '当前任务已过期、队列繁忙或目标相册不可用，无法自动重试，请重新选择照片',
        theme: widget.theme,
        icon: Icons.info_outline_rounded,
      );
      return false;
    } else {
      GlassToast.show(
        context,
        '已提交可定位失败项重试，已成功照片不会重复导入',
        theme: widget.theme,
        icon: Icons.refresh_rounded,
      );
      return true;
    }
  }

  Future<void> _handleMarkDateDone(
    ImportTriageBatch batch,
    List<String> photoIds,
  ) async {
    if (GuestShowcaseLockController.instance.locked ||
        _mutating ||
        photoIds.isEmpty) {
      return;
    }
    setState(() => _mutating = true);
    try {
      final changed = await widget.triageStore.setCompleted(
        batchId: batch.id,
        reportPhotoIds: _reportScope(batch.id),
        photoIds: photoIds,
        completed: true,
        canView: _canViewPhotoId,
      );
      if (!mounted) return;
      if (changed > 0) {
        _lastMarkedBatchId = batch.id;
        _lastMarkedPhotoIds = List<String>.unmodifiable(photoIds);
        _selectedPhotoIds.removeAll(photoIds);
        GlassToast.show(
          context,
          '已标记 $changed 张照片整理完成',
          theme: widget.theme,
          icon: Icons.check_circle_outline_rounded,
        );
      }
      await _reloadBatches();
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '保存整理进度失败，原有进度已保留',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
        await _reloadBatches();
      }
    } finally {
      if (mounted) setState(() => _mutating = false);
    }
  }

  Future<void> _handleUndoMarkDone() async {
    if (GuestShowcaseLockController.instance.locked ||
        _mutating ||
        _lastMarkedBatchId == null ||
        _lastMarkedPhotoIds.isEmpty) {
      return;
    }
    setState(() => _mutating = true);
    try {
      final reverted = await widget.triageStore.setCompleted(
        batchId: _lastMarkedBatchId!,
        reportPhotoIds: _reportScope(_lastMarkedBatchId!),
        photoIds: _lastMarkedPhotoIds,
        completed: false,
        canView: _canViewPhotoId,
      );
      if (!mounted) return;
      _lastMarkedBatchId = null;
      _lastMarkedPhotoIds = const <String>[];
      if (reverted > 0) {
        GlassToast.show(
          context,
          '已撤销 $reverted 张照片的完成标记',
          theme: widget.theme,
          icon: Icons.undo_rounded,
        );
      }
      await _reloadBatches();
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '撤销整理标记失败，请稍后重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
        await _reloadBatches();
      }
    } finally {
      if (mounted) setState(() => _mutating = false);
    }
  }

  Future<void> _handleConfirmAssignRequest(
    ImportTriageBatch batch,
    V124AlbumAssignCommitRequest request,
  ) async {
    if (GuestShowcaseLockController.instance.locked ||
        _mutating ||
        request.photoIds.isEmpty) {
      return;
    }
    final targetAlbum = widget.libraryStore.albumById(request.targetAlbumId);
    final space = widget.coupleSpaceStore;
    final selected = _selectedPhotoIds;
    final selectedForRequest = <String>{
      ...request.photoIds,
      ...request.excludedHiddenPhotoIds,
    };
    final pending = _latestPendingBatch(_batches);
    final visibleSelected = selected.where((id) {
      final entry = _findPublicEntryById(id);
      return entry != null && (!_onlyLiveFilter || entry.photo.isLivePhoto);
    }).toSet();
    final hiddenSelected = selected.difference(visibleSelected);
    final onlyVisible = _onlyVisibleAssignMode && hiddenSelected.isNotEmpty;
    final expected = onlyVisible ? visibleSelected : selected;
    final expectedExcluded = onlyVisible ? hiddenSelected : <String>{};
    final currentPartner = space?.space.partner?.memberId;
    if (targetAlbum == null ||
        _loadingBatches ||
        pending?.id != batch.id ||
        pending == null ||
        !pending.pendingPhotoIds.toSet().containsAll(selected) ||
        _selectedTargetAlbumId != request.targetAlbumId ||
        request.onlyVisibleMode != onlyVisible ||
        request.excludedHiddenPhotoIds.length != expectedExcluded.length ||
        !request.excludedHiddenPhotoIds.toSet().containsAll(expectedExcluded) ||
        request.isSharedAlbum != _isSharedAlbum(request.targetAlbumId) ||
        (request.isSharedAlbum && request.partnerMemberId != currentPartner) ||
        selectedForRequest.length != selected.length ||
        !selectedForRequest.containsAll(selected) ||
        request.photoIds.toSet().length != request.photoIds.length ||
        request.photoIds.length != expected.length ||
        !request.photoIds.toSet().containsAll(expected) ||
        (request.isSharedAlbum &&
            request.newlySharedPhotoCount !=
                _countNewlySharedPhotos(
                  request.photoIds,
                  request.targetAlbumId,
                )) ||
        !_hasSharedMoveAuthorization(request.targetAlbumId)) {
      GlassToast.show(
        context,
        '目标相册不可用或缺少共享移动授权，已中止归册',
        theme: widget.theme,
        icon: Icons.lock_outline_rounded,
      );
      return;
    }

    // 提交前逐张重新核对当前可见性与来源相册
    final bySourceAlbum = <String, List<String>>{};
    final authorizedIds = <String>[];
    for (final photoId in request.photoIds) {
      if (!_canViewPhotoId(photoId)) continue;
      final entry = _findPublicEntryById(photoId);
      if (entry == null) continue;
      authorizedIds.add(photoId);
      if (entry.album.albumId != request.targetAlbumId) {
        bySourceAlbum
            .putIfAbsent(entry.album.albumId, () => <String>[])
            .add(photoId);
      }
    }
    if (authorizedIds.length != request.photoIds.length) {
      GlassToast.show(
        context,
        '部分照片状态已变化，请重新核对预览后再归册',
        theme: widget.theme,
        icon: Icons.info_outline_rounded,
      );
      await _reloadBatches();
      return;
    }

    setState(() => _mutating = true);
    try {
      for (final entry in bySourceAlbum.entries) {
        widget.libraryStore.movePhotos(
          fromAlbumId: entry.key,
          toAlbumId: request.targetAlbumId,
          photoIds: entry.value,
        );
      }
      await widget.libraryStore.flushChanges();
      final destination = widget.libraryStore.albumById(request.targetAlbumId);
      final destinationIds = destination?.photos
          .map((photo) => photo.id)
          .toSet();
      if (widget.libraryStore.isStorageFrozen ||
          widget.libraryStore.loadFailed ||
          widget.libraryStore.hasUnpersistedChanges ||
          destinationIds == null ||
          !destinationIds.containsAll(authorizedIds)) {
        throw StateError(
          'Destination could not be verified after moving photos',
        );
      }
      final completed = await widget.triageStore.setCompleted(
        batchId: batch.id,
        reportPhotoIds: _reportScope(batch.id),
        photoIds: authorizedIds,
        completed: true,
        canView: _canViewPhotoId,
      );
      if (completed != authorizedIds.length) {
        throw StateError('Could not verify all triage completion updates');
      }
      if (!mounted) return;
      _selectedPhotoIds.removeAll(authorizedIds);
      _lastMarkedBatchId = batch.id;
      _lastMarkedPhotoIds = List<String>.unmodifiable(authorizedIds);
      GlassToast.show(
        context,
        '已归入「${request.targetAlbumTitle}」（${authorizedIds.length} 张）并标记整理完成',
        theme: widget.theme,
        icon: Icons.check_circle_outline_rounded,
      );
      await _reloadBatches();
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '归册或整理进度未能完全确认，请检查目标相册与待整理列表',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
        await _reloadBatches();
      }
    } finally {
      if (mounted) setState(() => _mutating = false);
    }
  }

  V124ImportFailureReason _mapFailureReason(String errorCode) {
    final lower = errorCode.toLowerCase();
    if (lower.contains('space') ||
        lower.contains('disk') ||
        lower.contains('enospc') ||
        lower.contains('storage_full')) {
      return V124ImportFailureReason.diskFull;
    }
    if (lower.contains('perm') ||
        lower.contains('security') ||
        lower.contains('denied') ||
        lower.contains('grant') ||
        lower.contains('auth')) {
      return V124ImportFailureReason.permissionChanged;
    }
    if (lower.contains('unreadable') ||
        lower.contains('not_found') ||
        lower.contains('missing') ||
        lower.contains('decode') ||
        lower.contains('corrupt') ||
        lower.contains('unsupported') ||
        lower.contains('open')) {
      return V124ImportFailureReason.fileUnreadable;
    }
    return V124ImportFailureReason.unknown;
  }

  List<V124ImportFailureItem> _mapFailureItems(
    BackgroundImportSummary summary,
  ) {
    if (summary.failureRecords.isNotEmpty) {
      return summary.failureRecords
          .map((record) {
            final reason = _mapFailureReason(record.errorCode);
            final requiresReselect =
                !record.retryable ||
                reason == V124ImportFailureReason.permissionChanged;
            return V124ImportFailureItem(
              itemId: record.itemId,
              displayName: record.displayName,
              reason: reason,
              detailText: record.errorCode.isNotEmpty ? record.errorCode : null,
              requiresReselect: requiresReselect,
            );
          })
          .toList(growable: false);
    }
    if (summary.failedCount <= 0) return const <V124ImportFailureItem>[];
    final nonRetryable = summary.failedCount > summary.retryableCount
        ? summary.failedCount - summary.retryableCount
        : 0;
    return <V124ImportFailureItem>[
      V124ImportFailureItem(
        itemId: '${summary.taskId}_summary_failure',
        displayName: '未能导入的 ${summary.failedCount} 张照片',
        reason: nonRetryable > 0
            ? V124ImportFailureReason.permissionChanged
            : V124ImportFailureReason.unknown,
        detailText: nonRetryable > 0
            ? '其中 $nonRetryable 张来源权限可能已失效，建议重新选择'
            : '可尝试直接重试',
        requiresReselect: nonRetryable > 0,
      ),
    ];
  }

  List<ImportReport> get _visibleHistoryReports =>
      _visibleHistoryReportsFor(_publicEntryIndex());

  List<ImportReport> _visibleHistoryReportsFor(
    Map<String, LibraryPhotoEntry> entriesById,
  ) {
    final library = widget.libraryStore;
    final space = widget.coupleSpaceStore;
    if (!library.isLoaded ||
        library.loadFailed ||
        library.isStorageFrozen ||
        (space != null &&
            (!space.isLoaded ||
                space.loadFailed ||
                space.isStorageFrozen ||
                space.isCurrentDeviceRevoked ||
                space.isAuthorizationUnverified))) {
      return const <ImportReport>[];
    }
    final trashedIds = library.trashItems
        .expand((item) => item.allPhotos)
        .map((photo) => photo.id)
        .toSet();
    return _history.reports
        .where((report) {
          final albumId = report.targetAlbumId;
          if (albumId == 'legacy' && report.photoIds.isEmpty) return false;
          if (albumId != 'legacy' && library.albumById(albumId) == null) {
            return false;
          }
          if (space?.mergeEngine.albumForMedia(albumId)?.isSealedSurprise ==
              true) {
            return false;
          }
          final photoIds = report.photoIds.toList(growable: false);
          if (photoIds.length != report.imported + report.skipped) {
            return false;
          }
          return photoIds.every((id) => _canViewPhotoId(
            id,
            entriesById: entriesById,
            trashedIds: trashedIds,
          ));
        })
        .toList(growable: false);
  }

  ImportReport? get _selectedHistoryReport =>
      _selectHistoryReport(_visibleHistoryReports);

  ImportReport? _selectHistoryReport(List<ImportReport> reports) {
    if (reports.isEmpty || _selectedReportId == '') return null;
    for (final report in reports) {
      if (report.batchId == _selectedReportId) return report;
    }
    return reports.first;
  }

  Future<void> _clearFinishedReports() async {
    if (GuestShowcaseLockController.instance.locked) return;
    final requestedIds = _visibleHistoryReports
        .where((report) => report.settled)
        .map((report) => report.batchId)
        .toSet();
    if (requestedIds.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除已结束的导入报告？'),
        content: const Text('将清除当前可见且已结束的报告记录，照片和待整理进度会保留。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            key: const Key('v125_confirm_clear_reports'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清除报告'),
          ),
        ],
      ),
    );
    if (!mounted ||
        confirmed != true ||
        GuestShowcaseLockController.instance.locked) {
      return;
    }
    final stillVisibleIds = _visibleHistoryReports
        .where(
          (report) => report.settled && requestedIds.contains(report.batchId),
        )
        .map((report) => report.batchId)
        .toSet();
    if (stillVisibleIds.isEmpty) return;
    final cleared = await _history.clearSettled(
      batchIds: stillVisibleIds,
      canClear: (report) =>
          mounted &&
          !GuestShowcaseLockController.instance.locked &&
          _visibleHistoryReports.any((item) => item.batchId == report.batchId),
    );
    if (!mounted || GuestShowcaseLockController.instance.locked) return;
    if (!cleared) {
      GlassToast.show(
        context,
        '清除失败，原有报告已保留',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    }
  }

  V124ImportReportViewData? _buildImportReportView(ImportReport? history) {
    final state = widget.coordinator.state;
    final summary = state.lastSummary;
    if (history != null) {
      final retryableCount = widget.coordinator
          .retryableCountForBatch(history.batchId)
          .clamp(0, history.failed);
      final failures = history.failureCodes.entries
          .map((entry) {
            final reason = _mapFailureReason(entry.value);
            return V124ImportFailureItem(
              itemId: '${history.batchId}_${entry.key}',
              displayName: '第 ${entry.key + 1} 张照片',
              reason: reason,
              requiresReselect:
                  retryableCount == 0 ||
                  reason == V124ImportFailureReason.permissionChanged,
            );
          })
          .toList(growable: false);
      return V124ImportReportViewData(
        taskId: history.batchId,
        selectedCount: history.totalRequested,
        importedCount: history.imported,
        skippedCount: history.skipped,
        failedCount: history.failed,
        cancelledCount: history.cancelled,
        unknownOutcomeCount: history.needsVerification,
        retryableCount: retryableCount,
        alreadyAssignedToAlbum: true,
        isRetrying: state.isActive,
        canRetryTask: retryableCount > 0 && !state.isActive,
        retryUnavailableHint: retryableCount == 0 && history.failed > 0
            ? '来源可能已失效，请重新选择照片。'
            : null,
        failureItems: failures,
      );
    }
    if (_history.reports.isNotEmpty || _history.loadFailed) return null;
    if (summary == null) return null;
    final summaryAlbumId = summary.targetAlbumId;
    if (!widget.libraryStore.isLoaded ||
        widget.libraryStore.loadFailed ||
        widget.libraryStore.isStorageFrozen ||
        widget.libraryStore.albumById(summaryAlbumId) == null ||
        (widget.coupleSpaceStore != null &&
            (!widget.coupleSpaceStore!.isLoaded ||
                widget.coupleSpaceStore!.loadFailed ||
                widget.coupleSpaceStore!.isStorageFrozen ||
                widget.coupleSpaceStore!.isCurrentDeviceRevoked ||
                widget.coupleSpaceStore!.isAuthorizationUnverified)) ||
        widget.coupleSpaceStore?.mergeEngine
                .albumForMedia(summaryAlbumId)
                ?.isSealedSurprise ==
            true) {
      return null;
    }
    final unknownCount =
        (summary.totalRequested - summary.succeededCount - summary.failedCount -
                summary.skippedCount)
            .clamp(0, summary.totalRequested);
    final bool canRetry =
        !state.isActive &&
        !summary.persistenceFailed &&
        !summary.cancelled &&
        summary.retryableCount > 0;
    return V124ImportReportViewData(
      taskId: summary.taskId,
      selectedCount: summary.totalRequested,
      importedCount: summary.succeededCount,
      skippedCount: summary.skippedCount,
      failedCount: summary.failedCount,
      retryableCount: summary.retryableCount,
      unknownOutcomeCount: summary.cancelled ? 0 : unknownCount,
      cancelledCount: summary.cancelled ? unknownCount : 0,
      alreadyAssignedToAlbum: summary.targetAlbumTitle.trim().isNotEmpty,
      isRetrying: state.isActive,
      canRetryTask: canRetry,
      retryUnavailableHint: summary.persistenceFailed
          ? '本次落盘未完成，保留原生恢复记录，请先处理存储空间后重试。'
          : null,
      failureItems: _mapFailureItems(summary),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (GuestShowcaseLockController.instance.locked) {
      return const SizedBox.shrink(key: Key('v125_import_locked'));
    }
    final theme = widget.theme;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final entriesById = _publicEntryIndex();
    final visibleReports = _visibleHistoryReportsFor(entriesById);
    final selectedReport = _selectHistoryReport(visibleReports);
    final report = _selectedReportId == '' ? null : _buildImportReportView(selectedReport);
    final known = _knownImports;
    final activeBatch = _latestPendingBatch(_batches, visibleReports: visibleReports);

    // 构造当前待整理批次的按日期分组与可见选中集合
    final entriesByDate = <String, List<LibraryPhotoEntry>>{};
    final visiblePhotoIds = <String>{};
    if (activeBatch != null) {
      for (final id in activeBatch.pendingPhotoIds) {
        final entry = entriesById[id];
        if (entry == null) continue;
        if (_onlyLiveFilter && !entry.photo.isLivePhoto) continue;
        visiblePhotoIds.add(id);
        final dayKey = entry.photo.dateLabel.trim().isNotEmpty
            ? entry.photo.dateLabel.trim()
            : '未知日期';
        entriesByDate
            .putIfAbsent(dayKey, () => <LibraryPhotoEntry>[])
            .add(entry);
      }
    }
    final sortedDays = entriesByDate.keys.toList()
      ..sort((a, b) => b.compareTo(a));
    final visibleSelectedIds = _selectedPhotoIds.intersection(visiblePhotoIds);
    final hiddenSelectedIds = _selectedPhotoIds.difference(visibleSelectedIds);

    final dateGroups = <V124TriageDateGroup>[
      for (final day in sortedDays)
        V124TriageDateGroup(
          dateKey: day,
          dateTitle: day,
          visibleCount: entriesByDate[day]!.length,
          selectedCount: entriesByDate[day]!
              .where((e) => _selectedPhotoIds.contains(e.photo.id))
              .length,
          doneCount: 0,
        ),
    ];

    final albums = widget.libraryStore.albums;
    final AlbumModel? targetAlbum = _selectedTargetAlbumId != null
        ? widget.libraryStore.albumById(_selectedTargetAlbumId!)
        : null;

    V124AlbumAssignImpactPreview? assignPreview;
    if (activeBatch != null &&
        targetAlbum != null &&
        _selectedPhotoIds.isNotEmpty) {
      final bool useOnlyVisible =
          _onlyVisibleAssignMode && hiddenSelectedIds.isNotEmpty;
      final List<String> included =
          (useOnlyVisible
                ? visibleSelectedIds.toList()
                : _selectedPhotoIds.toList())
            ..sort();
      final List<String> excluded = useOnlyVisible
          ? (hiddenSelectedIds.toList()..sort())
          : const <String>[];
      final bool isShared = _isSharedAlbum(targetAlbum.albumId);
      final bool canVerifyShared = _hasSharedMoveAuthorization(
        targetAlbum.albumId,
      );
      final partner = widget.coupleSpaceStore?.space.partner;
      assignPreview = V124AlbumAssignImpactPreview(
        targetAlbumId: targetAlbum.albumId,
        targetAlbumTitle: targetAlbum.title,
        selectedPhotoCount: included.length,
        includedPhotoIds: included,
        excludedHiddenPhotoIds: excluded,
        onlyVisibleMode: useOnlyVisible,
        isSharedAlbum: isShared,
        newVisiblePartnerId: isShared ? partner?.memberId : null,
        newVisiblePartnerLabel: isShared
            ? (partner?.displayName.trim().isNotEmpty == true
                  ? partner!.displayName.trim()
                  : '伴侣')
            : null,
        newlySharedPhotoCount: isShared
            ? _countNewlySharedPhotos(included, targetAlbum.albumId)
            : 0,
        canVerifySharingScope: canVerifyShared,
        authorizationValid:
            !widget.libraryStore.isStorageFrozen && canVerifyShared,
      );
    }

    final V124TriageBatchViewData triageData;
    if (_loadingBatches) {
      triageData = const V124TriageBatchViewData(
        status: V124TriageBatchStatus.loading,
      );
    } else if (_loadFailed) {
      triageData = const V124TriageBatchViewData(
        status: V124TriageBatchStatus.loadFailed,
        errorText: '待整理进度读取失败，原有照片与进度记录均已保留。',
      );
    } else if (activeBatch == null || activeBatch.pendingPhotoIds.isEmpty) {
      final bool canUndoForCurrentEmpty =
          _lastMarkedBatchId != null &&
          _lastMarkedPhotoIds.isNotEmpty &&
          (activeBatch?.id == _lastMarkedBatchId ||
              _batches.any((b) => b.id == _lastMarkedBatchId));
      triageData = V124TriageBatchViewData(
        status: V124TriageBatchStatus.empty,
        canUndoLastMark: canUndoForCurrentEmpty,
      );
    } else {
      final totalInBatch =
          activeBatch.pendingPhotoIds.length +
          activeBatch.completedPhotoIds.length;
      triageData = V124TriageBatchViewData(
        status: V124TriageBatchStatus.active,
        batchTitle: '继续整理这次导入（待整理 ${activeBatch.pendingPhotoIds.length} 张）',
        totalInBatch: totalInBatch,
        completedInBatch: activeBatch.completedPhotoIds.length,
        totalSelectedCount: _selectedPhotoIds.length,
        hiddenSelectedCount: hiddenSelectedIds.length,
        selectedPhotoIds: Set<String>.unmodifiable(_selectedPhotoIds),
        visibleSelectedPhotoIds: Set<String>.unmodifiable(visibleSelectedIds),
        canUndoLastMark:
            _lastMarkedBatchId == activeBatch.id &&
            _lastMarkedPhotoIds.isNotEmpty,
        dateGroups: dateGroups,
        assignPreview: assignPreview,
      );
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_history.loadFailed) const Text('导入报告读取失败，已有记录已保留。'),
          if (visibleReports.any((report) => report.settled))
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: const Key('v125_clear_reports'),
                onPressed: _clearFinishedReports,
                child: const Text('清除已结束的报告'),
              ),
            ),
          if (visibleReports.isNotEmpty) ...<Widget>[
            const Text('选择导入批次'),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                if (_batches.any(
                  (b) => b.pendingPhotoIds.any((id) => !known.contains(id)),
                ))
                  _buildFilterChip(
                    chipKey: const Key('v125_unreported_triage'),
                    label: '仅有待整理记录',
                    selected: _selectedReportId == '',
                    reduceMotion: reduceMotion,
                    onTap: () => _selectReport(''),
                  ),
                for (final item in visibleReports)
                  _buildFilterChip(
                    chipKey: ValueKey<String>(
                      'v125_import_report_${item.batchId}',
                    ),
                    label: _formatReportTime(item.createdAtMs),
                    selected: item.batchId == selectedReport?.batchId,
                    reduceMotion: reduceMotion,
                    onTap: () => _selectReport(item.batchId),
                  ),
              ],
            ),
            const SizedBox(height: 12),
          ],
          if (visibleReports.isEmpty &&
              widget.coordinator.state.lastSummary == null &&
              _batches.isNotEmpty)
            const Text('仅有待整理记录'),
          if (activeBatch != null &&
              activeBatch.pendingPhotoIds.isNotEmpty) ...<Widget>[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                _buildFilterChip(
                  chipKey: const Key('v124_triage_filter_all_chip'),
                  label: '全部待整理',
                  selected: !_onlyLiveFilter,
                  reduceMotion: reduceMotion,
                  onTap: () => setState(() => _onlyLiveFilter = false),
                ),
                _buildFilterChip(
                  chipKey: const Key('v124_triage_filter_live_chip'),
                  label: '仅看实况',
                  selected: _onlyLiveFilter,
                  reduceMotion: reduceMotion,
                  onTap: () => setState(() => _onlyLiveFilter = true),
                ),
                if (hiddenSelectedIds.isNotEmpty)
                  _buildFilterChip(
                    chipKey: const Key('v124_triage_assign_mode_chip'),
                    label: _onlyVisibleAssignMode
                        ? '归册范围：仅可见（排除 ${hiddenSelectedIds.length} 张）'
                        : '归册范围：全部已选（${_selectedPhotoIds.length} 张）',
                    selected: true,
                    reduceMotion: reduceMotion,
                    onTap: () => setState(
                      () => _onlyVisibleAssignMode = !_onlyVisibleAssignMode,
                    ),
                  ),
              ],
            ),
            if (_selectedPhotoIds.isNotEmpty && albums.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              Text(
                '选择目标相册以预览归册影响：',
                style: ThemeTypography.editorialCaptionStyle(
                  color: theme.textSecondary,
                  fontSize: 12.2,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  for (final album in albums)
                    _buildFilterChip(
                      chipKey: ValueKey<String>(
                        'v124_triage_target_album_${album.albumId}',
                      ),
                      label: _isSharedAlbum(album.albumId)
                          ? '${album.title}（共享）'
                          : album.title,
                      selected: _selectedTargetAlbumId == album.albumId,
                      reduceMotion: reduceMotion,
                      onTap: () => setState(() {
                        _selectedTargetAlbumId =
                            _selectedTargetAlbumId == album.albumId
                            ? null
                            : album.albumId;
                      }),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 12),
          ],
          V124ImportTriagePanel(
            theme: theme,
            importReport: report,
            triageBatch: triageData,
            onRetryFailedTaskAsync: _handleRetryFailedTask,
            onReselectExpiredSources:
                widget.onReselectExpiredSources ??
                () => unawaited(_reselectSources()),
            onToggleDateSelectAll: activeBatch == null
                ? null
                : (dayKey) {
                    final dayEntries =
                        entriesByDate[dayKey] ?? const <LibraryPhotoEntry>[];
                    if (dayEntries.isEmpty) return;
                    final dayIds = dayEntries.map((e) => e.photo.id).toSet();
                    final allSelected = dayIds.every(
                      _selectedPhotoIds.contains,
                    );
                    setState(() {
                      if (allSelected) {
                        _selectedPhotoIds.removeAll(dayIds);
                      } else {
                        _selectedPhotoIds.addAll(dayIds);
                      }
                    });
                  },
            onMarkDateDone: activeBatch == null
                ? null
                : (dayKey) {
                    final dayEntries =
                        entriesByDate[dayKey] ?? const <LibraryPhotoEntry>[];
                    final dayIds = dayEntries
                        .map((e) => e.photo.id)
                        .toList(growable: false);
                    unawaited(_handleMarkDateDone(activeBatch, dayIds));
                  },
            onUndoMarkDone: _handleUndoMarkDone,
            onConfirmAssignAlbumRequest: activeBatch == null
                ? null
                : (req) =>
                      unawaited(_handleConfirmAssignRequest(activeBatch, req)),
            onRetryLoadBatch: () => unawaited(_reloadBatches()),
          ),
        ],
      ),
    );
  }

  String _formatReportTime(int timestamp) {
    final date = DateTime.fromMillisecondsSinceEpoch(timestamp);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)} '
        '${two(date.hour)}:${two(date.minute)}:${two(date.second)}';
  }

  Widget _buildFilterChip({
    required Key chipKey,
    required String label,
    required bool selected,
    required bool reduceMotion,
    required VoidCallback onTap,
  }) {
    final theme = widget.theme;
    return Semantics(
      button: true,
      selected: selected,
      excludeSemantics: true,
      label: label,
      onTap: onTap,
      child: SpringPressable(
        key: chipKey,
        onTap: onTap,
        borderRadius: 999,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
          child: AnimatedContainer(
            duration: reduceMotion ? Duration.zero : AppMotion.quickSwitch,
            curve: AppMotion.switchCurve,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: selected ? theme.controlActiveBg : theme.surfaceSecondary,
              border: Border.all(
                color: selected ? theme.accent : theme.cardBorderColor,
              ),
            ),
            child: Text(
              label,
              style: ThemeTypography.metaStyle(
                color: selected ? theme.controlActiveFg : theme.textPrimary,
                fontSize: 12.2,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
