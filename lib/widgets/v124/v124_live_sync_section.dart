import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models/couple_space_model.dart';
import '../../services/album_library_store.dart';
import '../../services/guest_showcase_lock_controller.dart';
import '../../services/sync/couple_library_bridge.dart';
import '../../services/sync/couple_space_store.dart';
import '../../services/sync/couple_sync_protocol.dart';
import '../../services/sync/sync_transfer_queue_models.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../glass_toast.dart';
import 'v124_sync_receipt_panel.dart';

/// A1 / A2 正式业务接线容器：
/// - 消费真实 [CoupleSpaceStore] 与 [CoupleLibraryBridge]（`photoDelivery` / `refreshPhotoDelivery` /
///   `isRecoveredUpload` / `cancelRecoveredUpload` / `retryTransferQueueItem`）；
/// - 严禁使用任何固定假数据，接口返回 `null`（超时/旧端/繁忙）时诚实标为「暂无法确认」，不臆测原因；
/// - 配对、空间、权限或共享范围变化时立即丢弃过时的异步查询结果并清除旧细节。
class V124LiveSyncSection extends StatefulWidget {
  const V124LiveSyncSection({
    super.key,
    required this.store,
    required this.theme,
    this.bridge,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final CoupleLibraryBridge? bridge;

  @override
  State<V124LiveSyncSection> createState() => _V124LiveSyncSectionState();
}

class _V124LiveSyncSectionState extends State<V124LiveSyncSection> {
  bool _refreshingDelivery = false;
  bool _recoveryBusy = false;
  int _refreshEpoch = 0;
  int _scopeVersion = 0;
  String _lastScopeSignature = '';
  bool _lastRefreshInconclusive = false;
  List<String> _latestQueriedCanonicalIds = const <String>[];
  String? _selectedPeerId;

  String _computeScopeSignature() {
    final partner = widget.store.space.partner;
    final deviceIds = (partner?.devices.map((d) => d.deviceId).toList() ?? <String>[])
      ..sort();
    return [
      GuestShowcaseLockController.instance.locked ? 'L' : 'U',
      widget.store.isPaired ? '1' : '0',
      widget.store.isCurrentDeviceRevoked ? '1' : '0',
      widget.store.isOutboundSyncBlocked ? '1' : '0',
      widget.store.space.spaceId,
      partner?.memberId ?? '',
      deviceIds.join(','),
    ].join('|');
  }

  void _checkScopeAndInvalidateIfChanged({
    bool notify = true,
    bool force = false,
  }) {
    final nextSig = _computeScopeSignature();
    if (!force && nextSig == _lastScopeSignature) return;
    _lastScopeSignature = nextSig;
    _scopeVersion++;
    _refreshEpoch++;
    _refreshingDelivery = false;
    _lastRefreshInconclusive = false;
    _latestQueriedCanonicalIds = const <String>[];
    final validPeerIds = resolvePartnerDeviceLabels(widget.store)
        .map((d) => d.deviceId)
        .toSet();
    if (_selectedPeerId != null && !validPeerIds.contains(_selectedPeerId)) {
      _selectedPeerId = null;
    }
    if (notify && mounted) {
      setState(() {});
    }
  }

  void _handleSelectDevice(String? peerId) {
    if (GuestShowcaseLockController.instance.locked) return;
    final nextPeer = peerId?.trim().isEmpty == true ? null : peerId?.trim();
    if (nextPeer == _selectedPeerId) return;
    setState(() {
      _selectedPeerId = nextPeer;
      _refreshEpoch++;
      _refreshingDelivery = false;
      _lastRefreshInconclusive = false;
      _latestQueriedCanonicalIds = const <String>[];
    });
  }

  void _onExternalChanged() {
    if (!mounted) return;
    _checkScopeAndInvalidateIfChanged(notify: false);
    setState(() {});
  }

  void _attachListeners() {
    GuestShowcaseLockController.instance.addListener(_onExternalChanged);
    widget.store.addListener(_onExternalChanged);
    widget.store.transferQueueListenable.addListener(_onExternalChanged);
    widget.store.connectionStateListenable.addListener(_onExternalChanged);
    widget.bridge?.libraryStore.addListener(_onExternalChanged);
  }

  void _detachListeners(CoupleSpaceStore store, CoupleLibraryBridge? bridge) {
    GuestShowcaseLockController.instance.removeListener(_onExternalChanged);
    store.removeListener(_onExternalChanged);
    store.transferQueueListenable.removeListener(_onExternalChanged);
    store.connectionStateListenable.removeListener(_onExternalChanged);
    bridge?.libraryStore.removeListener(_onExternalChanged);
  }

  @override
  void initState() {
    super.initState();
    _lastScopeSignature = _computeScopeSignature();
    _attachListeners();
  }

  @override
  void didUpdateWidget(covariant V124LiveSyncSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store) ||
        !identical(oldWidget.bridge, widget.bridge)) {
      _detachListeners(oldWidget.store, oldWidget.bridge);
      _attachListeners();
      _checkScopeAndInvalidateIfChanged(notify: false, force: true);
    }
  }

  @override
  void dispose() {
    _detachListeners(widget.store, widget.bridge);
    super.dispose();
  }

  List<({String canonicalId, LibraryPhotoEntry entry, SyncPhotoRecord record})>
  _collectEligibleSharedPhotos() {
    final bridge = widget.bridge;
    if (bridge == null ||
        !widget.store.isPaired ||
        widget.store.isCurrentDeviceRevoked ||
        widget.store.isOutboundSyncBlocked ||
        !bridge.libraryStore.isLoaded ||
        bridge.libraryStore.loadFailed) {
      return const <({
        String canonicalId,
        LibraryPhotoEntry entry,
        SyncPhotoRecord record,
      })>[];
    }
    final engine = widget.store.mergeEngine;
    final seen = <String>{};
    final results =
        <({String canonicalId, LibraryPhotoEntry entry, SyncPhotoRecord record})>[];
    for (final entry in bridge.libraryStore.allPhotoEntries()) {
      final photo = entry.photo;
      if (bridge.isPhotoHiddenForMe(photo.id)) continue;
      if (!LibraryQuerySelector.isPublicSafeAssetPath(photo.assetPath)) continue;
      final canonicalId = engine.resolveCanonicalPhotoId(photo.id);
      if (!seen.add(canonicalId)) continue;
      final record = engine.photoForMedia(canonicalId);
      if (record == null ||
          record.albumId != entry.album.albumId ||
          record.layer != SpaceIsolationLayer.shared ||
          !record.isVisibleTo(widget.store.myMemberId)) {
        continue;
      }
      final albumRecord = engine.albumForMedia(record.albumId);
      if (albumRecord?.isSealedSurprise == true ||
          albumRecord?.layer != SpaceIsolationLayer.shared) {
        continue;
      }
      results.add((canonicalId: canonicalId, entry: entry, record: record));
    }
    return results;
  }

  ({PhotoDelivery? delivery, bool fromCurrentRound}) _resolvePeerEffectiveDelivery(
    String canonicalId,
    CoupleLibraryBridge bridge,
    String peerId,
    PartnerDeviceDeliveryCheck? check,
  ) {
    if (check != null &&
        !check.inconclusive &&
        check.results.containsKey(canonicalId)) {
      return (delivery: check.results[canonicalId], fromCurrentRound: true);
    }
    return (
      delivery: bridge.photoDelivery(canonicalId, peerId: peerId),
      fromCurrentRound: false,
    );
  }

  ({PhotoDelivery? delivery, bool fromCurrentRound}) _resolveOverviewEffectiveDelivery(
    String canonicalId,
    CoupleLibraryBridge bridge,
    List<PartnerDeviceLabel> partnerDevices,
    Map<String, PartnerDeviceDeliveryCheck> peerChecksById,
  ) {
    PhotoDelivery? best;
    var bestFromRound = false;
    for (final d in partnerDevices) {
      final resolved = _resolvePeerEffectiveDelivery(
        canonicalId,
        bridge,
        d.deviceId,
        peerChecksById[d.deviceId],
      );
      final candidate = resolved.delivery;
      if (candidate == null) continue;
      if (best == null) {
        best = candidate;
        bestFromRound = resolved.fromCurrentRound;
      } else if (candidate.fullySaved && !best.fullySaved) {
        best = candidate;
        bestFromRound = resolved.fromCurrentRound;
      } else if (candidate.fullySaved == best.fullySaved) {
        final candHasOrig = candidate.originalAtMs != null;
        final bestHasOrig = best.originalAtMs != null;
        if (candHasOrig && !bestHasOrig) {
          best = candidate;
          bestFromRound = resolved.fromCurrentRound;
        } else if (candHasOrig == bestHasOrig) {
          final candTs = candidate.latestConfirmedAtMs ?? -1;
          final bestTs = best.latestConfirmedAtMs ?? -1;
          if (candTs > bestTs) {
            best = candidate;
            bestFromRound = resolved.fromCurrentRound;
          }
        }
      }
    }
    return (delivery: best, fromCurrentRound: bestFromRound);
  }

  Future<void> _handleRefreshDelivery(
    List<String> canonicalIds, {
    String? targetPeerId,
  }) async {
    final bridge = widget.bridge;
    if (GuestShowcaseLockController.instance.locked ||
        bridge == null ||
        _refreshingDelivery ||
        canonicalIds.isEmpty) {
      return;
    }
    final epoch = ++_refreshEpoch;
    final scopeAtStart = _computeScopeSignature();
    final selectedAtStart = _selectedPeerId;
    final idSetAtStart = canonicalIds.toSet();
    setState(() {
      _refreshingDelivery = true;
      _lastRefreshInconclusive = false;
    });
    try {
      final result = await bridge.refreshPhotoDelivery(
        canonicalIds,
        targetPeerId: targetPeerId,
      );
      if (!mounted ||
          GuestShowcaseLockController.instance.locked ||
          epoch != _refreshEpoch ||
          _selectedPeerId != selectedAtStart ||
          _computeScopeSignature() != scopeAtStart) {
        return;
      }
      final currentEligible = _collectEligibleSharedPhotos()
          .map((e) => e.canonicalId)
          .toSet();
      if (!currentEligible.containsAll(idSetAtStart) ||
          currentEligible.length != idSetAtStart.length) {
        // 选中范围或共享可见性在查询期间发生变化，丢弃过时结果
        setState(() {
          _latestQueriedCanonicalIds = const <String>[];
          _lastRefreshInconclusive = false;
        });
        return;
      }
      setState(() {
        if (result == null) {
          _lastRefreshInconclusive = true;
        } else {
          _lastRefreshInconclusive = false;
          _latestQueriedCanonicalIds = List<String>.unmodifiable(canonicalIds);
        }
      });
      if (result == null && !GuestShowcaseLockController.instance.locked) {
        GlassToast.show(
          context,
          '本次未能确认对方保存回执（可能目标设备离线、繁忙或版本暂不支持），已保留有效历史记录',
          theme: widget.theme,
          icon: Icons.info_outline_rounded,
        );
      }
    } catch (_) {
      if (!mounted ||
          GuestShowcaseLockController.instance.locked ||
          epoch != _refreshEpoch) {
        return;
      }
      setState(() => _lastRefreshInconclusive = true);
    } finally {
      if (mounted && epoch == _refreshEpoch) {
        setState(() => _refreshingDelivery = false);
      }
    }
  }

  Future<void> _handleContinueRecovered(List<SyncTransferQueueItem> items) async {
    final bridge = widget.bridge;
    if (GuestShowcaseLockController.instance.locked ||
        bridge == null ||
        _recoveryBusy ||
        items.isEmpty) {
      return;
    }
    final scopeAtStart = _computeScopeSignature();
    setState(() => _recoveryBusy = true);
    var attempted = 0;
    try {
      for (final item in items) {
        if (!mounted ||
            GuestShowcaseLockController.instance.locked ||
            _computeScopeSignature() != scopeAtStart) {
          break;
        }
        if (!bridge.isRecoveredUpload(item.itemKey)) continue;
        attempted++;
        await widget.store.retryTransferQueueItem(item.itemKey);
      }
      if (mounted &&
          !GuestShowcaseLockController.instance.locked &&
          _computeScopeSignature() == scopeAtStart &&
          attempted > 0) {
        GlassToast.show(
          context,
          '已发起继续传输，请保持两台设备在同一局域网前台',
          theme: widget.theme,
          icon: Icons.sync_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _recoveryBusy = false);
      }
    }
  }

  Future<void> _handleCancelRecoveredTask(
    String confirmedTaskKey,
    List<SyncTransferQueueItem> currentRecovered,
  ) async {
    final bridge = widget.bridge;
    if (GuestShowcaseLockController.instance.locked ||
        bridge == null ||
        _recoveryBusy) {
      return;
    }
    final expectedKey = _buildRecoveryTaskKey(currentRecovered);
    if (expectedKey.isEmpty || expectedKey != confirmedTaskKey) {
      return;
    }
    final scopeAtStart = _computeScopeSignature();
    final keysToCancel = currentRecovered.map((e) => e.itemKey).toList();
    setState(() => _recoveryBusy = true);
    var cancelledCount = 0;
    var failedCount = 0;
    try {
      for (final key in keysToCancel) {
        if (!mounted ||
            GuestShowcaseLockController.instance.locked ||
            _computeScopeSignature() != scopeAtStart) {
          break;
        }
        if (!bridge.isRecoveredUpload(key)) continue;
        final ok = await bridge.cancelRecoveredUpload(key);
        if (ok) {
          cancelledCount++;
        } else {
          failedCount++;
        }
      }
      if (mounted &&
          !GuestShowcaseLockController.instance.locked &&
          _computeScopeSignature() == scopeAtStart) {
        if (cancelledCount > 0 && failedCount == 0) {
          GlassToast.show(
            context,
            '已取消 $cancelledCount 项后续传输（已发送的内容不会被收回）',
            theme: widget.theme,
            icon: Icons.check_circle_outline_rounded,
          );
        } else if (failedCount > 0) {
          GlassToast.show(
            context,
            '已取消 $cancelledCount 项，另有 $failedCount 项未能取消，请稍后刷新查看',
            theme: widget.theme,
            icon: Icons.error_outline_rounded,
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() => _recoveryBusy = false);
      }
    }
  }

  static String _buildRecoveryTaskKey(List<SyncTransferQueueItem> recovered) {
    if (recovered.isEmpty) return '';
    final keys = recovered.map((e) => e.itemKey).toList()..sort();
    return keys.join('|');
  }

  static String _formatClock(int epochMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    String pad(int v) => v.toString().padLeft(2, '0');
    return '${pad(dt.month)}-${pad(dt.day)} ${pad(dt.hour)}:${pad(dt.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    // 访客锁开启时立即遮蔽同步中心明细、设备名、相册名与数量
    if (GuestShowcaseLockController.instance.locked) {
      return const SizedBox.shrink();
    }
    // 严格遵守单人未配对零冗余原则：未配对不渲染伴侣同步进度面板
    if (!widget.store.isPaired) {
      return const SizedBox.shrink();
    }

    final bridge = widget.bridge;
    final bool isRevokedOrBlocked =
        widget.store.isCurrentDeviceRevoked || widget.store.isOutboundSyncBlocked;

    if (isRevokedOrBlocked) {
      return Padding(
        padding: const EdgeInsets.only(top: 14),
        child: V124SyncReceiptPanel(
          key: const Key('v124_live_sync_receipt_panel'),
          theme: widget.theme,
          receipt: const V124SyncReceiptViewData(
            state: V124SyncBatchState.revoked,
            connectionLine: '同步授权已失效',
            nextStepHint: '',
            batchSummaryLine: '',
          ),
          recovery: V124SyncRecoveryViewData(
            taskKey: 'revoked',
            scopeVersion: _scopeVersion,
            state: V124RecoveryState.revoked,
            remainingPhotoCount: 0,
            headline: '',
            detail: '',
          ),
        ),
      );
    }

    if (bridge == null) {
      return const SizedBox.shrink();
    }

    final queueSnapshot = widget.store.transferQueueListenable.value;
    final conn = widget.store.connectionStateListenable.value;
    final bool liveConnected =
        conn.liveConnected || queueSnapshot.autoConnectedViaLan;

    // 1) A2 真实可恢复上传队列（仅包含 bridge.isRecoveredUpload 认可的缩略图/原图上传）
    final recoveredItems = queueSnapshot.items
        .where((item) => bridge.isRecoveredUpload(item.itemKey))
        .toList(growable: false);
    final recoveryTaskKey = _buildRecoveryTaskKey(recoveredItems);
    final V124SyncRecoveryViewData? recoveryData = recoveredItems.isEmpty
        ? null
        : V124SyncRecoveryViewData(
            taskKey: recoveryTaskKey,
            scopeVersion: _scopeVersion,
            state: V124RecoveryState.resumable,
            remainingPhotoCount: recoveredItems
                .map((e) => e.photoId)
                .toSet()
                .length,
            headline: '上次还有 ${recoveredItems.length} 项上传未完成',
            detail: '仅针对已记录的缩略图/原图上传。继续传输前会重新校验源文件与配对范围，不保证从断点续传，可能需要重新发送。',
            isActionInFlight: _recoveryBusy,
            canContinue: true,
            canCancel: true,
          );

    // 2) A1 共享照片去重汇总与真实对端回执状态
    final eligiblePhotos = _collectEligibleSharedPhotos();
    if (eligiblePhotos.isEmpty && recoveryData == null && !queueSnapshot.hasItems) {
      return const SizedBox.shrink();
    }

    final queueByPhoto = <String, List<SyncTransferQueueItem>>{};
    for (final item in queueSnapshot.items) {
      if (item.direction != SyncTransferDirection.upload) continue;
      final canonical = widget.store.mergeEngine.resolveCanonicalPhotoId(
        item.photoId,
      );
      queueByPhoto
          .putIfAbsent(canonical, () => <SyncTransferQueueItem>[])
          .add(item);
    }

    final partnerDevices = resolvePartnerDeviceLabels(widget.store);
    final selectedDevice = _selectedPeerId == null
        ? null
        : partnerDevices
            .where((d) => d.deviceId == _selectedPeerId)
            .firstOrNull;
    final effectiveSelectedPeerId = selectedDevice?.deviceId;

    final peerChecksById = <String, PartnerDeviceDeliveryCheck>{};
    PartnerDeviceLabel? latestCheckDevice;
    PartnerDeviceDeliveryCheck? latestCheck;
    for (final d in partnerDevices) {
      final check = bridge.lastDeliveryCheckForPeer(d.deviceId);
      if (check == null) continue;
      peerChecksById[d.deviceId] = check;
      if (latestCheck == null ||
          check.checkOrder > latestCheck.checkOrder ||
          (check.checkOrder == latestCheck.checkOrder &&
              check.checkedAtMs > latestCheck.checkedAtMs)) {
        latestCheck = check;
        latestCheckDevice = d;
      }
    }
    final PartnerDeviceDeliveryCheck? peerCheck =
        effectiveSelectedPeerId != null
        ? peerChecksById[effectiveSelectedPeerId]
        : null;
    final bool hasEffectivePeerRound =
        peerCheck != null && !peerCheck.inconclusive;
    final bool anyPeerHasEffectiveRound = peerChecksById.values.any(
      (c) => !c.inconclusive,
    );

    final perDeviceDisplayConfirmedCounts = <String, int>{
      for (final d in partnerDevices) d.deviceId: 0,
    };

    final albumMap = <String, List<V124SyncPhotoView>>{};
    final albumConfirmedCount = <String, int>{};
    final albumTitles = <String, String>{};
    var effectiveFullySavedCount = 0;
    var effectiveMissingMotionCount = 0;
    var histFullySavedCount = 0;
    var histMissingMotionCount = 0;
    var activeTransferringCount = 0;
    int? latestConfirmedAtMs;

    for (final item in eligiblePhotos) {
      final photo = item.entry.photo;
      final summary = bridge.resolvePhotoDeliverySummary(item.canonicalId);
      for (final d in partnerDevices) {
        final effPeer = _resolvePeerEffectiveDelivery(
          item.canonicalId,
          bridge,
          d.deviceId,
          peerChecksById[d.deviceId],
        );
        if (effPeer.delivery?.fullySaved == true) {
          perDeviceDisplayConfirmedCounts[d.deviceId] =
              (perDeviceDisplayConfirmedCounts[d.deviceId] ?? 0) + 1;
        }
      }

      final PhotoDelivery? histDelivery = effectiveSelectedPeerId != null
          ? bridge.photoDelivery(
              item.canonicalId,
              peerId: effectiveSelectedPeerId,
            )
          : null;
      final bool histFullySaved = effectiveSelectedPeerId != null
          ? histDelivery?.fullySaved == true
          : summary.unionFullySaved;
      final bool histOrigPendingMotion = effectiveSelectedPeerId != null
          ? (histDelivery != null &&
                histDelivery.originalAtMs != null &&
                histDelivery.requiresMotion &&
                histDelivery.motionAtMs == null)
          : summary.unionHasOriginalPendingMotion;
      final int? histLatestTs = effectiveSelectedPeerId != null
          ? histDelivery?.latestConfirmedAtMs
          : (summary.unionLatestConfirmedAtMs ?? summary.latestOriginalAtMs);
      final int? histOrigTs = effectiveSelectedPeerId != null
          ? histDelivery?.originalAtMs
          : summary.latestOriginalAtMs;

      if (histFullySaved) {
        histFullySavedCount++;
      } else if (histOrigPendingMotion) {
        histMissingMotionCount++;
      }

      if (effectiveSelectedPeerId != null) {
        if (histDelivery?.originalAtMs != null) {
          if (latestConfirmedAtMs == null ||
              histDelivery!.originalAtMs! > latestConfirmedAtMs) {
            latestConfirmedAtMs = histDelivery!.originalAtMs;
          }
        }
        if (histDelivery?.motionAtMs != null) {
          if (latestConfirmedAtMs == null ||
              histDelivery!.motionAtMs! > latestConfirmedAtMs) {
            latestConfirmedAtMs = histDelivery!.motionAtMs;
          }
        }
      } else {
        for (final ev in summary.perDevice.values) {
          final ts = ev.latestConfirmedAtMs;
          if (ts != null &&
              (latestConfirmedAtMs == null || ts > latestConfirmedAtMs)) {
            latestConfirmedAtMs = ts;
          }
        }
      }

      final resolvedView = effectiveSelectedPeerId != null
          ? _resolvePeerEffectiveDelivery(
              item.canonicalId,
              bridge,
              effectiveSelectedPeerId,
              peerCheck,
            )
          : _resolveOverviewEffectiveDelivery(
              item.canonicalId,
              bridge,
              partnerDevices,
              peerChecksById,
            );
      final delivery = resolvedView.delivery;
      final bool fromCurrentRound = resolvedView.fromCurrentRound;

      final qItems =
          queueByPhoto[item.canonicalId] ?? const <SyncTransferQueueItem>[];
      final origQueue = qItems
          .where(
            (q) =>
                q.direction == SyncTransferDirection.upload &&
                q.tier == SyncBlobTier.original,
          )
          .firstOrNull;
      final motionQueue = qItems
          .where(
            (q) =>
                q.direction == SyncTransferDirection.upload &&
                q.tier == SyncBlobTier.motion,
          )
          .firstOrNull;

      final bool origConfirmed = delivery?.originalAtMs != null;
      final bool requiresMotion =
          delivery?.requiresMotion ?? item.record.isMotionPhoto;
      final bool motionConfirmed = delivery?.motionAtMs != null;
      final bool fullySaved = delivery?.fullySaved == true;

      if (fullySaved) {
        effectiveFullySavedCount++;
        albumConfirmedCount[item.entry.album.albumId] =
            (albumConfirmedCount[item.entry.album.albumId] ?? 0) + 1;
      } else if (origConfirmed && requiresMotion && !motionConfirmed) {
        effectiveMissingMotionCount++;
      }

      final bool isUploading = qItems.any(
        (q) =>
            q.status == SyncTransferItemStatus.transferring ||
            q.status == SyncTransferItemStatus.queued,
      );
      if (isUploading) {
        activeTransferringCount++;
      }

      V124SyncComponentStatus resolveCompStatus({
        required bool confirmed,
        required SyncTransferQueueItem? queueItem,
      }) {
        if (confirmed) return V124SyncComponentStatus.peerConfirmed;
        if (queueItem != null) {
          return switch (queueItem.status) {
            SyncTransferItemStatus.transferring ||
            SyncTransferItemStatus.queued =>
              V124SyncComponentStatus.transferring,
            SyncTransferItemStatus.completed =>
              V124SyncComponentStatus.sentWaitingAck,
            SyncTransferItemStatus.failed => V124SyncComponentStatus.failed,
          };
        }
        return V124SyncComponentStatus.unknown;
      }

      String? formatCompTime(int? ts) {
        if (ts == null) return null;
        return fromCurrentRound
            ? '本次 ${_formatClock(ts)}'
            : '历史 ${_formatClock(ts)}';
      }

      final components = <V124SyncComponentView>[
        V124SyncComponentView(
          id: '${item.canonicalId}_orig',
          kind: V124SyncComponentKind.original,
          status: resolveCompStatus(
            confirmed: origConfirmed,
            queueItem: origQueue,
          ),
          transferredBytes: origQueue?.transferredBytes,
          totalBytes: origQueue != null && origQueue.totalBytes > 0
              ? origQueue.totalBytes
              : photo.fileSizeBytes,
          confirmedTimeLabel: formatCompTime(delivery?.originalAtMs),
          errorReason: origQueue?.lastErrorMessage,
          // H1 契约未提供单独补传按钮时严禁展示无依据动作
          canSupplement: false,
        ),
        if (requiresMotion)
          V124SyncComponentView(
            id: '${item.canonicalId}_motion',
            kind: V124SyncComponentKind.motion,
            status: resolveCompStatus(
              confirmed: motionConfirmed,
              queueItem: motionQueue,
            ),
            transferredBytes: motionQueue?.transferredBytes,
            totalBytes: motionQueue != null && motionQueue.totalBytes > 0
                ? motionQueue.totalBytes
                : null,
            confirmedTimeLabel: formatCompTime(delivery?.motionAtMs),
            errorReason: motionQueue?.lastErrorMessage,
            canSupplement: false,
          ),
      ];

      final String histNoteSuffix;
      if (histFullySaved && histLatestTs != null) {
        histNoteSuffix = '；历史曾完整确认 ${_formatClock(histLatestTs)}';
      } else if (histFullySaved) {
        histNoteSuffix = '；历史曾完整确认';
      } else if (histOrigTs != null) {
        histNoteSuffix = '；历史曾确认原图 ${_formatClock(histOrigTs)}';
      } else {
        histNoteSuffix = '';
      }

      final bool checkedByLatestInOverview =
          effectiveSelectedPeerId == null &&
          latestCheck != null &&
          !latestCheck.inconclusive &&
          latestCheck.results.containsKey(item.canonicalId);

      final String photoSummary;
      if (fullySaved) {
        final ts = delivery?.latestConfirmedAtMs;
        if (fromCurrentRound) {
          photoSummary = ts != null
              ? '本次已完整确认（${_formatClock(ts)}）'
              : '本次已完整确认';
        } else {
          photoSummary = ts != null
              ? '历史曾完整确认（${_formatClock(ts)}）'
              : '历史曾完整确认';
        }
      } else if (origConfirmed && requiresMotion && !motionConfirmed) {
        photoSummary = fromCurrentRound
            ? '本次仅原图确认，实况视频本次未确认（对方可在照片详情重新获取实况$histNoteSuffix）'
            : '历史曾确认原图，实况视频待确认（对方可在照片详情重新获取实况）';
      } else if (!origConfirmed && requiresMotion && motionConfirmed) {
        photoSummary = fromCurrentRound
            ? '本次仅实况视频确认，原图本次未确认（未确认不代表对方已删除$histNoteSuffix）'
            : '历史状态未完整确认，请重新核对';
      } else if (effectiveSelectedPeerId != null && fromCurrentRound) {
        photoSummary = '本次未确认（未确认不代表对方已删除$histNoteSuffix）';
      } else if (checkedByLatestInOverview && latestCheckDevice != null) {
        photoSummary =
            '最近核对（${latestCheckDevice.displayLabel}）未确认（未确认不代表对方已删除$histNoteSuffix）';
      } else if (isUploading) {
        photoSummary = '正在传输';
      } else if (components.any(
        (c) => c.status == V124SyncComponentStatus.failed,
      )) {
        photoSummary = '传输未完成，可重试';
      } else if (components.every(
        (c) =>
            c.status == V124SyncComponentStatus.sentWaitingAck ||
            c.status == V124SyncComponentStatus.peerConfirmed,
      )) {
        photoSummary = '已发送，等待对方确认';
      } else {
        photoSummary = '等待对方下载或待查询回执';
      }

      albumTitles[item.entry.album.albumId] = item.entry.album.title;
      albumMap
          .putIfAbsent(item.entry.album.albumId, () => <V124SyncPhotoView>[])
          .add(
            V124SyncPhotoView(
              photoId: item.canonicalId,
              displayName: photo.caption.trim().isNotEmpty
                  ? photo.caption.trim()
                  : photo.dateLabel.isNotEmpty
                  ? '${photo.dateLabel} · ${photo.id}'
                  : photo.id,
              statusSummary: photoSummary,
              components: components,
              stillOnlyNote: !requiresMotion ? '仅发送静图' : null,
            ),
          );
    }

    final albumGroups = <V124SyncAlbumGroupView>[
      for (final entry in albumMap.entries)
        V124SyncAlbumGroupView(
          albumId: entry.key,
          albumTitle: albumTitles[entry.key] ?? entry.key,
          confirmedPhotoCount: albumConfirmedCount[entry.key] ?? 0,
          totalPhotoCount: entry.value.length,
          photos: entry.value,
        ),
    ];

    final totalEligible = eligiblePhotos.length;
    final V124SyncBatchState batchState;
    if (_refreshingDelivery) {
      batchState = V124SyncBatchState.loading;
    } else if (totalEligible == 0) {
      batchState = V124SyncBatchState.empty;
    } else if (effectiveFullySavedCount == totalEligible) {
      batchState = V124SyncBatchState.allConfirmed;
    } else if (activeTransferringCount > 0) {
      batchState = V124SyncBatchState.transferring;
    } else if (effectiveMissingMotionCount > 0 || effectiveFullySavedCount > 0) {
      batchState = V124SyncBatchState.partialConfirmed;
    } else {
      batchState = V124SyncBatchState.sentWaitingAck;
    }

    final String connectionLine = _refreshingDelivery
        ? '正在向对方核对已保存的照片…'
        : liveConnected
        ? '已连接同一局域网 · 照片保存状态'
        : '当前未实时连线 · 显示最近记录';

    final bool targetOnline = selectedDevice != null
        ? selectedDevice.isOnline
        : liveConnected;
    final PartnerDeviceDeliveryCheck? activeCheck =
        effectiveSelectedPeerId != null ? peerCheck : latestCheck;
    final bool activeInconclusive =
        _lastRefreshInconclusive || activeCheck?.inconclusive == true;

    final String? lastCheckStatusLine;
    if (selectedDevice != null) {
      if (activeInconclusive) {
        lastCheckStatusLine = peerCheck != null
            ? '最近核对（${_formatClock(peerCheck.checkedAtMs)}）：本次未能确认，已保留有效历史'
            : '最近核对：本次未能确认，已保留有效历史';
      } else if (peerCheck != null) {
        lastCheckStatusLine =
            '最近核对（${_formatClock(peerCheck.checkedAtMs)}）：已核对 ${peerCheck.checkedCount} 张，本次完整确认 ${peerCheck.confirmedCount} 张';
      } else {
        lastCheckStatusLine = null;
      }
    } else {
      if (_lastRefreshInconclusive && latestCheck == null) {
        lastCheckStatusLine = '最近核对：本次未能确认，已保留有效历史';
      } else if (latestCheck != null && latestCheckDevice != null) {
        if (_lastRefreshInconclusive || latestCheck.inconclusive) {
          lastCheckStatusLine =
              '最近核对（${latestCheckDevice.displayLabel} · ${_formatClock(latestCheck.checkedAtMs)}）：本次未能确认，已保留有效历史';
        } else {
          lastCheckStatusLine =
              '最近核对（${latestCheckDevice.displayLabel} · ${_formatClock(latestCheck.checkedAtMs)}）：已核对 ${latestCheck.checkedCount} 张，本次完整确认 ${latestCheck.confirmedCount} 张';
        }
      } else {
        lastCheckStatusLine = null;
      }
    }

    final String scopeCaption = selectedDevice == null
        ? '仅核对原图和所需实况视频，不含独立留声 · 至少一台设备曾确认，不代表全部设备'
        : '仅核对原图和所需实况视频，不含独立留声 · 仅定向核对 ${selectedDevice.displayLabel}';

    final bool roundHasUnconfirmed =
        activeCheck != null &&
        !activeCheck.inconclusive &&
        activeCheck.confirmedCount < activeCheck.checkedCount;

    final String nextStepHint;
    if (activeInconclusive) {
      nextStepHint =
          '本次未能收到有效回执（可能对方离线、繁忙或版本暂不支持），不能据此判断原因；已保留历史记录，请稍后重试。';
    } else if (effectiveMissingMotionCount > 0) {
      nextStepHint =
          '有 $effectiveMissingMotionCount 张实况照片原图已确认、实况视频待确认（整张不计入已保存）；对方可在照片详情重新获取实况。';
    } else if (roundHasUnconfirmed) {
      final unconfirmed = activeCheck.checkedCount - activeCheck.confirmedCount;
      nextStepHint =
          '本次核对有 $unconfirmed 张照片未得到确认（未确认不代表对方已删除）；已保留原有历史确认记录，可稍后重试核对。';
    } else if (effectiveFullySavedCount == totalEligible && totalEligible > 0) {
      nextStepHint = '所有当前共享照片均已核对到保存回执（历史回执不证明当前原件仍在，亦不作为清理原图依据）。';
    } else if (selectedDevice != null && !selectedDevice.isOnline) {
      nextStepHint = '所选设备「${selectedDevice.displayLabel}」当前离线，不会自动切换到其他设备查询。';
    } else if (liveConnected) {
      nextStepHint = '文件发完不等同于对方已保存，点击下方按钮可向对方核对真实保存状态。';
    } else {
      nextStepHint = '两台设备连上同一局域网后，可点击查询核对对方已保存的照片。';
    }

    final String summaryLine;
    if (totalEligible == 0) {
      summaryLine = '当前暂无共享相册照片';
    } else if (selectedDevice != null) {
      if (activeInconclusive) {
        summaryLine =
            '${selectedDevice.displayLabel} · 本次未能确认（历史曾完整确认 $histFullySavedCount/$totalEligible 张）';
      } else if (hasEffectivePeerRound) {
        summaryLine = effectiveMissingMotionCount > 0
            ? '${selectedDevice.displayLabel} · 本次完整确认 ${peerCheck.confirmedCount}/${peerCheck.checkedCount} 张 · $effectiveMissingMotionCount 张实况待确认（历史曾完整确认 $histFullySavedCount/$totalEligible 张）'
            : '${selectedDevice.displayLabel} · 本次完整确认 ${peerCheck.confirmedCount}/${peerCheck.checkedCount} 张（历史曾完整确认 $histFullySavedCount/$totalEligible 张）';
      } else {
        summaryLine = histMissingMotionCount > 0
            ? '${selectedDevice.displayLabel} · 历史曾完整确认 $histFullySavedCount/$totalEligible 张 · $histMissingMotionCount 张实况待确认'
            : '${selectedDevice.displayLabel} · 历史曾完整确认 $histFullySavedCount/$totalEligible 张';
      }
    } else {
      if (anyPeerHasEffectiveRound) {
        summaryLine = effectiveMissingMotionCount > 0
            ? '当前确认 $effectiveFullySavedCount/$totalEligible 张 · $effectiveMissingMotionCount 张实况待确认（历史曾完整确认 $histFullySavedCount/$totalEligible 张）'
            : '当前确认 $effectiveFullySavedCount/$totalEligible 张（历史曾完整确认 $histFullySavedCount/$totalEligible 张）';
      } else if (activeInconclusive) {
        summaryLine = '本次未能确认（历史曾完整确认 $histFullySavedCount/$totalEligible 张）';
      } else if (histFullySavedCount == 0 && histMissingMotionCount == 0) {
        summaryLine = '对方已保存 0/$totalEligible 张';
      } else {
        summaryLine = histMissingMotionCount > 0
            ? '历史曾完整确认 $histFullySavedCount/$totalEligible 张 · $histMissingMotionCount 张实况待确认'
            : '历史曾完整确认 $histFullySavedCount/$totalEligible 张';
      }
    }

    final deviceTabs = <V124SyncDeviceTabView>[
      for (final d in partnerDevices)
        V124SyncDeviceTabView(
          deviceId: d.deviceId,
          label: d.displayLabel,
          confirmedCount: perDeviceDisplayConfirmedCounts[d.deviceId] ?? 0,
          totalCount: totalEligible,
          isOnline: d.isOnline,
        ),
    ];

    final canonicalIds = eligiblePhotos.map((e) => e.canonicalId).toList();
    final reduceMotion = AppMotion.reduceMotionOf(context);

    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: AnimatedOpacity(
        opacity: 1.0,
        duration: reduceMotion ? Duration.zero : AppMotion.quickSwitch,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Semantics(
              header: true,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 8, left: 2),
                child: Text(
                  '照片保存回执与恢复队列',
                  style: ThemeTypography.sectionHeadingStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 15,
                  ),
                ),
              ),
            ),
            V124SyncReceiptPanel(
              key: const Key('v124_live_sync_receipt_panel'),
              theme: widget.theme,
              receipt: V124SyncReceiptViewData(
                state: batchState,
                connectionLine: connectionLine,
                nextStepHint: nextStepHint,
                batchSummaryLine: summaryLine,
                confirmedPhotoCount: effectiveFullySavedCount,
                totalPhotoCount: totalEligible,
                missingMotionCount: effectiveMissingMotionCount,
                lastConfirmedTimeLabel: latestConfirmedAtMs != null
                    ? _formatClock(latestConfirmedAtMs)
                    : null,
                lastCheckStatusLine: lastCheckStatusLine,
                scopeCaption: scopeCaption,
                deviceTabs: deviceTabs,
                selectedDeviceId: effectiveSelectedPeerId,
                isRealtimeConnected: targetOnline,
                canQueryPeer:
                    totalEligible > 0 && !_refreshingDelivery && targetOnline,
                canSupplementMissing: false,
                albums: albumGroups,
              ),
              recovery: recoveryData,
              onSelectDevice: partnerDevices.isNotEmpty
                  ? _handleSelectDevice
                  : null,
              onQueryPeer:
                  totalEligible > 0 && !_refreshingDelivery && targetOnline
                  ? () => unawaited(
                      _handleRefreshDelivery(
                        canonicalIds,
                        targetPeerId: effectiveSelectedPeerId,
                      ),
                    )
                  : null,
              onContinueRecovery: recoveryData != null && !_recoveryBusy
                  ? () => unawaited(_handleContinueRecovered(recoveredItems))
                  : null,
              onCancelRecoveryTask: recoveryData != null && !_recoveryBusy
                  ? (confirmedKey) => unawaited(
                      _handleCancelRecoveredTask(confirmedKey, recoveredItems),
                    )
                  : null,
            ),
            if (_latestQueriedCanonicalIds.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6, left: 4),
                child: Text(
                  '最近一次主动核对范围：${_latestQueriedCanonicalIds.length} 张共享照片。',
                  style: ThemeTypography.monoMetaStyle(
                    color: widget.theme.textSecondary,
                    fontSize: 11,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
