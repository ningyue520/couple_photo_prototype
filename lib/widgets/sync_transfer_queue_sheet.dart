import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../services/guest_showcase_lock_controller.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/couple_sync_protocol.dart';
import '../services/sync/sync_transfer_queue_models.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'gallery_modal_sheet.dart';
import 'glass_toast.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';

/// O-42 / O-43 同步结果回执统计：
/// - 严格区分“对端已确认送达（照片维度，实况须主图与动态组件均确认）”与“仅本机发送完成（文件维度）”；
/// - 旧端无对端确认信号或仅有文件数时，绝不伪造“已送达”或将文件数推算成照片张数。
@immutable
class SyncPhotoDeliveryReceiptSummary {
  const SyncPhotoDeliveryReceiptSummary({
    required this.confirmedPhotoCount,
    required this.localUploadCompletedFiles,
    required this.localDownloadCompletedFiles,
    required this.failedFiles,
    required this.activeFiles,
    required this.partialLiveFailureCount,
    required this.hasPeerConfirmationSignal,
  });

  final int confirmedPhotoCount;
  final int localUploadCompletedFiles;
  final int localDownloadCompletedFiles;
  final int failedFiles;
  final int activeFiles;
  final int partialLiveFailureCount;
  final bool hasPeerConfirmationSignal;
}

/// 断网 → 恢复传输单次边沿轻提示状态机（O-43）：
/// - 仅在“曾处于未连线/中断且存在待传/失败项”之后首次切换为“已连线并恢复传输”时返回 `true`；
/// - 连续进度回调与重复状态事件严格去重，不会反复弹窗。
class SyncReconnectToastGate {
  bool _sawDisconnectedWithWork = false;
  bool _hasObserved = false;

  bool recordState({
    required bool isConnected,
    required bool hasActiveWork,
    required bool hasPendingOrFailed,
  }) {
    if (!_hasObserved) {
      _hasObserved = true;
      if (!isConnected && hasPendingOrFailed) {
        _sawDisconnectedWithWork = true;
      }
      return false;
    }
    if (!isConnected) {
      if (hasPendingOrFailed) {
        _sawDisconnectedWithWork = true;
      }
      return false;
    }
    if (_sawDisconnectedWithWork && hasActiveWork) {
      _sawDisconnectedWithWork = false;
      return true;
    }
    if (!hasPendingOrFailed && !hasActiveWork) {
      _sawDisconnectedWithWork = false;
    }
    return false;
  }

  void reset() {
    _sawDisconnectedWithWork = false;
    _hasObserved = false;
  }
}

/// O-42 / O-43 / 回执纯逻辑展示层（与底层协议解耦，缺失对端信号时安全降级）。
class SyncTransferQueuePresentation {
  SyncTransferQueuePresentation._();

  static const int minStableSpeedSamples = 3;
  static const double minReliableSpeedBytesPerSec = 1024.0;
  static const double maxStableSpreadRatio = 0.35;

  /// 判断近期滑动速度样本是否足够稳定以展示估算时间（波动过大或样本不足返回 `false`）。
  static bool isSpeedStable(List<double> samples) {
    if (samples.length < minStableSpeedSamples) return false;
    var minVal = double.infinity;
    var maxVal = 0.0;
    var sum = 0.0;
    for (final s in samples) {
      if (!s.isFinite || s < minReliableSpeedBytesPerSec) {
        return false;
      }
      if (s < minVal) minVal = s;
      if (s > maxVal) maxVal = s;
      sum += s;
    }
    final avg = sum / samples.length;
    if (avg < minReliableSpeedBytesPerSec) return false;
    return ((maxVal - minVal) / avg) <= maxStableSpreadRatio;
  }

  /// 估算剩余秒数：离线、未知总量、速度不稳定或无剩余字节时返回 `null`（隐藏估算时间）。
  static int? estimateRemainingSeconds({
    required SyncTransferQueueSnapshot snapshot,
    required List<double> speedSamples,
    required bool isOffline,
  }) {
    if (isOffline || !snapshot.isActive || snapshot.totalCount <= 0) {
      return null;
    }
    if (!isSpeedStable(speedSamples)) {
      return null;
    }
    var remainingBytes = 0;
    var activeChecked = 0;
    for (final item in snapshot.items) {
      if (item.status == SyncTransferItemStatus.queued ||
          item.status == SyncTransferItemStatus.transferring) {
        if (item.totalBytes <= 0) {
          // 存在未知大小文件时禁止估算时间
          return null;
        }
        activeChecked++;
        remainingBytes += math.max(0, item.totalBytes - item.transferredBytes);
      }
    }
    if (activeChecked == 0 || remainingBytes <= 0) {
      return null;
    }
    final avgSpeed =
        speedSamples.reduce((a, b) => a + b) / speedSamples.length;
    if (!avgSpeed.isFinite || avgSpeed < minReliableSpeedBytesPerSec) {
      return null;
    }
    return (remainingBytes / avgSpeed).ceil().clamp(1, 86400);
  }

  static String formatEta(int seconds) {
    final safe = math.max(1, seconds);
    if (safe < 60) return '约 $safe 秒';
    final mins = safe ~/ 60;
    final remSec = safe % 60;
    if (mins < 60) {
      return remSec == 0 ? '约 $mins 分钟' : '约 $mins 分 $remSec 秒';
    }
    final hours = mins ~/ 60;
    final remMin = mins % 60;
    return remMin == 0 ? '约 $hours 小时' : '约 $hours 小时 $remMin 分';
  }

  /// 计算回执统计：仅当主图与（若存在）实况动态组件均获对端确认时，才计为 1 张“已送达”。
  static SyncPhotoDeliveryReceiptSummary summarizeReceipts(
    List<SyncTransferQueueItem> items, {
    Set<String> peerConfirmedItemKeys = const <String>{},
  }) {
    var localUploadCompleted = 0;
    var localDownloadCompleted = 0;
    var failed = 0;
    var active = 0;
    final uploadByPhoto = <String, List<SyncTransferQueueItem>>{};

    for (final item in items) {
      switch (item.status) {
        case SyncTransferItemStatus.completed:
          if (item.direction == SyncTransferDirection.upload) {
            localUploadCompleted++;
          } else {
            localDownloadCompleted++;
          }
        case SyncTransferItemStatus.failed:
          failed++;
        case SyncTransferItemStatus.queued:
        case SyncTransferItemStatus.transferring:
          active++;
      }
      if (item.direction == SyncTransferDirection.upload &&
          item.photoId.trim().isNotEmpty &&
          (item.tier == SyncBlobTier.original ||
              item.tier == SyncBlobTier.thumbnail ||
              item.tier == SyncBlobTier.motion)) {
        uploadByPhoto
            .putIfAbsent(item.photoId, () => <SyncTransferQueueItem>[])
            .add(item);
      }
    }

    var confirmedPhotos = 0;
    var partialLiveFailures = 0;
    final bool hasPeerSignal = peerConfirmedItemKeys.isNotEmpty;

    for (final photoItems in uploadByPhoto.values) {
      final hasMotion = photoItems.any((e) => e.tier == SyncBlobTier.motion);
      final hasStill = photoItems.any(
        (e) =>
            e.tier == SyncBlobTier.original || e.tier == SyncBlobTier.thumbnail,
      );
      if (hasMotion &&
          photoItems.any((e) => e.status == SyncTransferItemStatus.failed)) {
        partialLiveFailures++;
      }
      if (!hasPeerSignal) continue;
      final bool allCompletedAndAcked = photoItems.every(
        (e) =>
            e.status == SyncTransferItemStatus.completed &&
            peerConfirmedItemKeys.contains(e.itemKey),
      );
      // 实况照片必须主图和动态组件均获对端确认才计 1 张“已送达”
      if (allCompletedAndAcked && (hasStill || !hasMotion)) {
        confirmedPhotos++;
      }
    }

    return SyncPhotoDeliveryReceiptSummary(
      confirmedPhotoCount: confirmedPhotos,
      localUploadCompletedFiles: localUploadCompleted,
      localDownloadCompletedFiles: localDownloadCompleted,
      failedFiles: failed,
      activeFiles: active,
      partialLiveFailureCount: partialLiveFailures,
      hasPeerConfirmationSignal: hasPeerSignal,
    );
  }

  /// 主标题进度文案：严格使用“个文件”，禁止把文件条数推算成照片数；未知总量不显示 `/0`。
  static String buildProgressHeadline(
    SyncTransferQueueSnapshot snapshot, {
    Set<String> peerConfirmedItemKeys = const <String>{},
  }) {
    if (!snapshot.hasItems) {
      return '当前队列已全部传完';
    }
    if (snapshot.totalCount <= 0) {
      return '已处理 ${snapshot.completedCount} 个文件';
    }
    final summary = summarizeReceipts(
      snapshot.items,
      peerConfirmedItemKeys: peerConfirmedItemKeys,
    );
    if (snapshot.activeCount == 0 && !snapshot.hasFailures) {
      if (summary.hasPeerConfirmationSignal &&
          summary.confirmedPhotoCount > 0 &&
          summary.localUploadCompletedFiles > 0) {
        return '已送达 ${summary.confirmedPhotoCount} 张（共 ${snapshot.completedCount} 个文件）';
      }
      if (summary.localUploadCompletedFiles > 0) {
        return '本机发送完成 ${snapshot.completedCount}/${snapshot.totalCount} 个文件';
      }
      return '已完成 ${snapshot.completedCount}/${snapshot.totalCount} 个文件';
    }
    return '已完成 ${snapshot.completedCount}/${snapshot.totalCount} 个文件';
  }

  /// 进度补充说明（剩余数量、稳定估算时间、等待对端确认或实况部分失败提示）。
  static String buildSubProgressLine({
    required SyncTransferQueueSnapshot snapshot,
    required List<double> speedSamples,
    required bool isOffline,
    Set<String> peerConfirmedItemKeys = const <String>{},
  }) {
    if (!snapshot.hasItems) return '';
    final summary = summarizeReceipts(
      snapshot.items,
      peerConfirmedItemKeys: peerConfirmedItemKeys,
    );
    final parts = <String>[];
    if (snapshot.activeCount > 0) {
      parts.add('剩余 ${snapshot.activeCount} 个文件');
      final etaSec = estimateRemainingSeconds(
        snapshot: snapshot,
        speedSamples: speedSamples,
        isOffline: isOffline,
      );
      if (etaSec != null) {
        parts.add('预计 ${formatEta(etaSec)}');
      }
    }
    if (snapshot.hasFailures) {
      if (snapshot.completedCount > 0) {
        parts.add('已保留 ${snapshot.completedCount} 个成功项');
      }
      parts.add('${snapshot.failedCount} 个文件待重试');
      if (summary.partialLiveFailureCount > 0) {
        parts.add('含实况动态组件未完成');
      }
    } else if (snapshot.activeCount == 0 &&
        summary.localUploadCompletedFiles > 0 &&
        !summary.hasPeerConfirmationSignal) {
      parts.add('等待对端确认送达');
    }
    return parts.join(' · ');
  }

  /// 单条传输项的诚实状态标签：仅在收到对端确认时标“已送达”，否则标“本机发送完成 · 等待确认”。
  static String itemStatusLabel(
    SyncTransferQueueItem item, {
    bool peerConfirmed = false,
  }) {
    switch (item.status) {
      case SyncTransferItemStatus.completed:
        if (item.direction == SyncTransferDirection.download) {
          return '本机已接收';
        }
        return peerConfirmed ? '已送达' : '本机发送完成 · 等待确认';
      case SyncTransferItemStatus.failed:
        return '传输未完成';
      case SyncTransferItemStatus.transferring:
        return item.totalBytes > 0
            ? '${SyncTransferQueueTracker.formatBytes(item.transferredBytes)} / ${SyncTransferQueueTracker.formatBytes(item.totalBytes)}'
            : '传输中（大小未知）';
      case SyncTransferItemStatus.queued:
        return item.totalBytes > 0
            ? '等待传输 · ${SyncTransferQueueTracker.formatBytes(item.totalBytes)}'
            : '等待传输';
    }
  }
}

/// F-05 / O-42 / O-43 顶栏可视化局域网传输队列面板：
/// - 实时展示文件进度、剩余数量与稳定速度估算时间（速度波动或未知总量自动隐藏时间）；
/// - 断网时说明等待同一局域网恢复且保留真实进度（绝不承诺锁屏常驻），恢复传输每次边沿轻提示一次；
/// - 部分失败时保留成功项并支持切换「仅看失败」，复用单条与全量断点重传入口；
/// - 无对端确认信号时如实标注「本机发送完成 · 等待确认」，绝不伪造「已送达」。
Future<void> showSyncTransferQueueSheet(
  BuildContext context, {
  required CoupleSpaceStore store,
  required AdaptivePhotoTheme theme,
  CoupleLibraryBridge? coupleLibraryBridge,
  Set<String> peerConfirmedItemKeys = const <String>{},
}) {
  V3HapticsBridge.trigger('light_tap');
  return showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    sheetKey: const Key('sync_transfer_queue_sheet'),
    title: '照片与声音传输队列',
    maxHeightFactor: 0.78,
    builder: (sheetCtx) {
      return _SyncTransferQueueBody(
        store: store,
        theme: theme,
        coupleLibraryBridge: coupleLibraryBridge,
        peerConfirmedItemKeys: peerConfirmedItemKeys,
      );
    },
  );
}

class _SyncTransferQueueBody extends StatefulWidget {
  const _SyncTransferQueueBody({
    required this.store,
    required this.theme,
    this.coupleLibraryBridge,
    this.peerConfirmedItemKeys = const <String>{},
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final CoupleLibraryBridge? coupleLibraryBridge;
  final Set<String> peerConfirmedItemKeys;

  @override
  State<_SyncTransferQueueBody> createState() => _SyncTransferQueueBodyState();
}

class _SyncTransferQueueBodyState extends State<_SyncTransferQueueBody> {
  final Set<String> _retryingKeys = <String>{};
  final Set<String> _cancellingKeys = <String>{};
  String? _armedCancelItemKey;
  final List<double> _recentSpeedSamples = <double>[];
  final SyncReconnectToastGate _reconnectGate = SyncReconnectToastGate();
  bool _retryingAll = false;
  bool _showFailedOnly = false;
  double? _lastRecordedSpeed;
  int _lastObservedBytesSig = -1;

  @override
  void initState() {
    super.initState();
    widget.store.transferQueueListenable.addListener(_onQueueOrConnChanged);
    widget.store.connectionStateListenable.addListener(_onQueueOrConnChanged);
    _syncMetricsAndTransition(allowToast: false);
  }

  @override
  void didUpdateWidget(covariant _SyncTransferQueueBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      oldWidget.store.transferQueueListenable.removeListener(
        _onQueueOrConnChanged,
      );
      oldWidget.store.connectionStateListenable.removeListener(
        _onQueueOrConnChanged,
      );
      widget.store.transferQueueListenable.addListener(_onQueueOrConnChanged);
      widget.store.connectionStateListenable.addListener(_onQueueOrConnChanged);
      _recentSpeedSamples.clear();
      _reconnectGate.reset();
      _lastRecordedSpeed = null;
      _lastObservedBytesSig = -1;
      _syncMetricsAndTransition(allowToast: false);
    }
  }

  @override
  void dispose() {
    widget.store.transferQueueListenable.removeListener(_onQueueOrConnChanged);
    widget.store.connectionStateListenable.removeListener(
      _onQueueOrConnChanged,
    );
    super.dispose();
  }

  bool _isConnectedFor(
    SyncTransferQueueSnapshot snapshot,
    CoupleConnectionBadgeSnapshot conn,
  ) {
    return snapshot.autoConnectedViaLan || conn.liveConnected;
  }

  void _onQueueOrConnChanged() {
    if (!mounted) return;
    _syncMetricsAndTransition(allowToast: true);
  }

  void _syncMetricsAndTransition({required bool allowToast}) {
    final snapshot = widget.store.transferQueueListenable.value;
    final conn = widget.store.connectionStateListenable.value;
    final connected = _isConnectedFor(snapshot, conn);
    final hasPendingOrFailed = snapshot.isActive || snapshot.hasFailures;

    if (!connected || !snapshot.isActive) {
      _recentSpeedSamples.clear();
      _lastRecordedSpeed = null;
      _lastObservedBytesSig = -1;
    } else if (snapshot.speedBytesPerSec.isFinite &&
        snapshot.speedBytesPerSec > 0) {
      var bytesSum = 0;
      for (final item in snapshot.items) {
        bytesSum += item.transferredBytes;
      }
      final speedChanged =
          _lastRecordedSpeed == null ||
          (snapshot.speedBytesPerSec - _lastRecordedSpeed!).abs() >= 1.0 ||
          bytesSum != _lastObservedBytesSig;
      if (speedChanged) {
        _lastRecordedSpeed = snapshot.speedBytesPerSec;
        _lastObservedBytesSig = bytesSum;
        _recentSpeedSamples.add(snapshot.speedBytesPerSec);
        if (_recentSpeedSamples.length > 4) {
          _recentSpeedSamples.removeAt(0);
        }
      }
    }

    if (!snapshot.hasFailures && _showFailedOnly && mounted) {
      setState(() => _showFailedOnly = false);
    }

    final shouldToastResume = _reconnectGate.recordState(
      isConnected: connected,
      hasActiveWork: snapshot.isActive,
      hasPendingOrFailed: hasPendingOrFailed,
    );
    if (allowToast &&
        shouldToastResume &&
        mounted &&
        !GuestShowcaseLockController.instance.locked) {
      GlassToast.show(
        context,
        '同一局域网已恢复，正在继续传输',
        theme: widget.theme,
        icon: Icons.wifi_tethering_rounded,
      );
    }
  }

  Future<void> _retrySingle(String itemKey) async {
    if (GuestShowcaseLockController.instance.locked ||
        _retryingKeys.contains(itemKey) ||
        _cancellingKeys.contains(itemKey)) {
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      if (_armedCancelItemKey == itemKey) _armedCancelItemKey = null;
      _retryingKeys.add(itemKey);
    });
    try {
      await widget.store.retryTransferQueueItem(itemKey);
    } finally {
      if (mounted) {
        setState(() => _retryingKeys.remove(itemKey));
      }
    }
  }

  Future<void> _cancelRecoveredSingle(String itemKey) async {
    final bridge = widget.coupleLibraryBridge;
    if (GuestShowcaseLockController.instance.locked ||
        bridge == null ||
        _retryingKeys.contains(itemKey) ||
        _cancellingKeys.contains(itemKey) ||
        _armedCancelItemKey != itemKey) {
      return;
    }
    if (!bridge.isRecoveredUpload(itemKey)) {
      setState(() => _armedCancelItemKey = null);
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _armedCancelItemKey = null;
      _cancellingKeys.add(itemKey);
    });
    try {
      final ok = await bridge.cancelRecoveredUpload(itemKey);
      if (mounted && !GuestShowcaseLockController.instance.locked) {
        GlassToast.show(
          context,
          ok ? '已取消该项后续传输（已发送内容不会被收回）' : '该恢复项状态已变化，未能取消',
          theme: widget.theme,
          icon: ok ? Icons.check_circle_outline_rounded : Icons.info_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _cancellingKeys.remove(itemKey));
      }
    }
  }

  Set<String> _resolveEffectivePeerConfirmedKeys(
    SyncTransferQueueSnapshot snapshot,
  ) {
    final bridge = widget.coupleLibraryBridge;
    if (!widget.store.isPaired ||
        widget.store.isCurrentDeviceRevoked ||
        widget.store.isOutboundSyncBlocked) {
      return const <String>{};
    }
    if (bridge == null) {
      return widget.peerConfirmedItemKeys;
    }
    final devices = resolvePartnerDeviceLabels(widget.store);
    if (devices.isEmpty) return const <String>{};
    final confirmed = Set<String>.of(widget.peerConfirmedItemKeys);
    for (final item in snapshot.items) {
      if (item.direction != SyncTransferDirection.upload) continue;
      // 严禁用原图回执标记缩略图或语音
      if (item.tier != SyncBlobTier.original && item.tier != SyncBlobTier.motion) {
        continue;
      }
      final summary = bridge.resolvePhotoDeliverySummary(item.photoId);
      for (final evidence in summary.perDevice.values) {
        if (item.tier == SyncBlobTier.original && evidence.originalAtMs != null) {
          confirmed.add(item.itemKey);
          break;
        }
        if (item.tier == SyncBlobTier.motion && evidence.motionAtMs != null) {
          confirmed.add(item.itemKey);
          break;
        }
      }
    }
    return confirmed;
  }

  Future<void> _retryAllFailed() async {
    if (GuestShowcaseLockController.instance.locked || _retryingAll) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() => _retryingAll = true);
    try {
      await widget.store.retryAllFailedTransferItems();
    } finally {
      if (mounted) {
        setState(() => _retryingAll = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final maxBodyHeight = (MediaQuery.sizeOf(context).height * 0.56).clamp(
      240.0,
      460.0,
    );

    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        GuestShowcaseLockController.instance,
        widget.store.transferQueueListenable,
        widget.store.connectionStateListenable,
      ]),
      builder: (context, _) {
        if (GuestShowcaseLockController.instance.locked) {
          _armedCancelItemKey = null;
          return const SizedBox.shrink();
        }
        final snapshot = widget.store.transferQueueListenable.value;
        final conn = widget.store.connectionStateListenable.value;
        final bool isConnected = _isConnectedFor(snapshot, conn);
        final bool isOffline = !isConnected;
        final effectiveConfirmed = _resolveEffectivePeerConfirmedKeys(snapshot);
        if (_armedCancelItemKey != null &&
            (widget.coupleLibraryBridge == null ||
                !widget.coupleLibraryBridge!.isRecoveredUpload(
                  _armedCancelItemKey!,
                ) ||
                !snapshot.items.any((e) => e.itemKey == _armedCancelItemKey))) {
          _armedCancelItemKey = null;
        }
        final hasCompleted = snapshot.completedCount > 0;
        final bool showFailureFilterToggle =
            snapshot.hasFailures && hasCompleted;
        final bool effectiveFailedOnly =
            _showFailedOnly && snapshot.hasFailures;
        final List<SyncTransferQueueItem> visibleItems = effectiveFailedOnly
            ? snapshot.items
                  .where((e) => e.status == SyncTransferItemStatus.failed)
                  .toList(growable: false)
            : snapshot.items;

        final String connectionBanner;
        if (isConnected) {
          connectionBanner = '同 Wi-Fi / 热点免扫码已自动连线 · 支持断点续传';
        } else if (snapshot.hasItems &&
            (snapshot.isActive || snapshot.hasFailures)) {
          connectionBanner =
              '网络已中断 · 等待同一局域网恢复，已有进度已保留，恢复连线并保持应用在前台即可继续';
        } else if (snapshot.autoDiscoveryActive) {
          connectionBanner = '正在同 Wi-Fi / 热点自动寻找伴侣设备，保持应用在前台即可续传';
        } else {
          connectionBanner = '等待同一局域网恢复，连上同一 Wi-Fi 或个人热点后打开应用将继续续传';
        }

        final headline = SyncTransferQueuePresentation.buildProgressHeadline(
          snapshot,
          peerConfirmedItemKeys: effectiveConfirmed,
        );
        final subProgress = SyncTransferQueuePresentation.buildSubProgressLine(
          snapshot: snapshot,
          speedSamples: _recentSpeedSamples,
          isOffline: isOffline,
          peerConfirmedItemKeys: effectiveConfirmed,
        );
        final bool showSpeedBadge =
            !isOffline && snapshot.formattedSpeedLabel.isNotEmpty;

        return SizedBox(
          height: maxBodyHeight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              OpticalSurfaceCard(
                theme: theme,
                borderRadius: 16,
                compact: true,
                color: theme.surfaceSecondary.withValues(
                  alpha: theme.isLight ? 0.65 : 0.55,
                ),
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                headline,
                                key: const Key('transfer_queue_progress_text'),
                                style: ThemeTypography.sectionHeadingStyle(
                                  color: theme.textPrimary,
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (subProgress.isNotEmpty) ...<Widget>[
                                const SizedBox(height: 3),
                                Text(
                                  subProgress,
                                  key: const Key(
                                    'transfer_queue_subprogress_text',
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: snapshot.hasFailures
                                        ? theme.dangerColor
                                        : theme.accent,
                                    fontSize: 11.8,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 3),
                              Text(
                                connectionBanner,
                                key: const Key(
                                  'transfer_queue_connection_banner',
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.editorialCaptionStyle(
                                  color: theme.textSecondary,
                                  fontSize: 11.8,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (showSpeedBadge) ...<Widget>[
                          const SizedBox(width: 8),
                          Container(
                            key: const Key('transfer_queue_speed_text'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.accent.withValues(alpha: 0.14),
                            ),
                            child: Text(
                              snapshot.formattedSpeedLabel,
                              style: ThemeTypography.monoMetaStyle(
                                color: theme.accent,
                                fontSize: 11.8,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (snapshot.hasItems && snapshot.totalCount > 0) ...<Widget>[
                      const SizedBox(height: 10),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: AnimatedSwitcher(
                          duration: reduceMotion
                              ? Duration.zero
                              : AppMotion.quickSwitch,
                          child: LinearProgressIndicator(
                            key: ValueKey<bool>(snapshot.hasFailures),
                            value: snapshot.progressRatio,
                            minHeight: 5,
                            backgroundColor: theme.cardBorderColor.withValues(
                              alpha: 0.5,
                            ),
                            valueColor: AlwaysStoppedAnimation<Color>(
                              snapshot.hasFailures
                                  ? theme.dangerColor
                                  : theme.accent,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (snapshot.hasFailures || hasCompleted) ...<Widget>[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  alignment: WrapAlignment.end,
                  children: <Widget>[
                    if (showFailureFilterToggle)
                      Semantics(
                        button: true,
                        selected: effectiveFailedOnly,
                        label: effectiveFailedOnly
                            ? '当前仅看失败项，点击显示全部'
                            : '仅看失败项',
                        child: SpringPressable(
                          key: const Key('transfer_queue_failed_filter_btn'),
                          onTap: () {
                            V3HapticsBridge.trigger('light_tap');
                            setState(() => _showFailedOnly = !_showFailedOnly);
                          },
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minHeight: 44,
                              minWidth: 44,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              heightFactor: 1.0,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: effectiveFailedOnly
                                      ? theme.dangerColor.withValues(
                                          alpha: 0.14,
                                        )
                                      : theme.surfaceSecondary,
                                  border: Border.all(
                                    color: effectiveFailedOnly
                                        ? theme.dangerColor.withValues(
                                            alpha: 0.45,
                                          )
                                        : theme.cardBorderColor,
                                    width: theme.cardBorderWidth,
                                  ),
                                ),
                                child: Text(
                                  effectiveFailedOnly
                                      ? '查看全部 (${snapshot.items.length})'
                                      : '仅看失败 (${snapshot.failedCount})',
                                  style: ThemeTypography.metaStyle(
                                    color: effectiveFailedOnly
                                        ? theme.dangerColor
                                        : theme.textSecondary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (snapshot.hasFailures)
                      Semantics(
                        button: true,
                        label: '重传全部失败项',
                        child: SpringPressable(
                          key: const Key('transfer_queue_retry_all_btn'),
                          onTap: _retryingAll
                              ? null
                              : () => unawaited(_retryAllFailed()),
                          borderRadius: 999,
                          rippleColor: theme.controlActiveFg,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minHeight: 44,
                              minWidth: 44,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              heightFactor: 1.0,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.controlActiveBg,
                                ),
                                child: Text(
                                  _retryingAll
                                      ? '正在重传…'
                                      : '重传全部失败 (${snapshot.failedCount})',
                                  style: ThemeTypography.metaStyle(
                                    color: theme.controlActiveFg,
                                    fontSize: 12.2,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (hasCompleted)
                      Semantics(
                        button: true,
                        label: '清理已完成条目',
                        child: SpringPressable(
                          key: const Key('transfer_queue_clear_completed_btn'),
                          onTap: () {
                            V3HapticsBridge.trigger('light_tap');
                            widget.store.clearCompletedTransferItems();
                          },
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minHeight: 44,
                              minWidth: 44,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              heightFactor: 1.0,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.surfaceSecondary,
                                  border: Border.all(
                                    color: theme.cardBorderColor,
                                    width: theme.cardBorderWidth,
                                  ),
                                ),
                                child: Text(
                                  '清理已完成',
                                  style: ThemeTypography.metaStyle(
                                    color: theme.textSecondary,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              Expanded(
                child: visibleItems.isEmpty
                    ? Center(
                        child: Text(
                          '暂无正在传输的照片或声音，新增照片后会在同一局域网下自动同步',
                          textAlign: TextAlign.center,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: theme.textSecondary,
                            fontSize: 13,
                          ),
                        ),
                      )
                    : ListView.builder(
                        key: const Key('transfer_queue_list'),
                        physics: const BouncingScrollPhysics(),
                        itemCount: visibleItems.length,
                        itemBuilder: (context, index) {
                          final item = visibleItems[index];
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _buildItemRow(
                              theme,
                              item,
                              effectivePeerConfirmed: effectiveConfirmed,
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildItemRow(
    AdaptivePhotoTheme theme,
    SyncTransferQueueItem item, {
    required Set<String> effectivePeerConfirmed,
  }) {
    final isFailed = item.status == SyncTransferItemStatus.failed;
    final bridge = widget.coupleLibraryBridge;
    final isRecovered = bridge != null && bridge.isRecoveredUpload(item.itemKey);
    final isRetrying = _retryingKeys.contains(item.itemKey);
    final isCancelling = _cancellingKeys.contains(item.itemKey);
    final isItemBusy = isRetrying || isCancelling;
    final isCancelArmed =
        isRecovered && !isItemBusy && _armedCancelItemKey == item.itemKey;
    final peerConfirmed = effectivePeerConfirmed.contains(item.itemKey);

    final statusIcon = switch (item.status) {
      SyncTransferItemStatus.completed =>
        peerConfirmed || item.direction == SyncTransferDirection.download
            ? Icons.check_circle_rounded
            : Icons.check_circle_outline_rounded,
      SyncTransferItemStatus.failed => Icons.error_outline_rounded,
      SyncTransferItemStatus.transferring => Icons.sync_rounded,
      SyncTransferItemStatus.queued => Icons.schedule_rounded,
    };
    final statusColor = switch (item.status) {
      SyncTransferItemStatus.completed =>
        peerConfirmed || item.direction == SyncTransferDirection.download
            ? theme.successColor
            : theme.accent,
      SyncTransferItemStatus.failed => theme.dangerColor,
      SyncTransferItemStatus.transferring => theme.accent,
      SyncTransferItemStatus.queued => theme.textSecondary,
    };

    final statusText = SyncTransferQueuePresentation.itemStatusLabel(
      item,
      peerConfirmed: peerConfirmed,
    );
    final resumeBadge = item.isResumed
        ? ' · 断点续传 · ${item.resumeLabel}'
        : '';

    return OpticalSurfaceCard(
      theme: theme,
      borderRadius: 14,
      compact: true,
      suppressShadow: true,
      color: theme.cardSurfaceBg,
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Icon(statusIcon, size: 18, color: statusColor),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      item.displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.bodyStyle(
                        color: theme.textPrimary,
                        fontSize: 13.4,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${item.tierLabel} · ${item.directionLabel} · $statusText$resumeBadge',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: theme.textSecondary,
                        fontSize: 11.4,
                      ),
                    ),
                    if (isFailed && item.lastErrorMessage.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 2),
                      Text(
                        item.lastErrorMessage,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: theme.dangerColor,
                          fontSize: 11.2,
                        ),
                      ),
                    ] else if (item.status ==
                        SyncTransferItemStatus.transferring) ...<Widget>[
                      const SizedBox(height: 5),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: item.progressRatio > 0 ? item.progressRatio : null,
                          minHeight: 3.5,
                          backgroundColor: theme.cardBorderColor.withValues(
                            alpha: 0.4,
                          ),
                          valueColor: AlwaysStoppedAnimation<Color>(theme.accent),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (isFailed) ...<Widget>[
                const SizedBox(width: 6),
                Semantics(
                  button: true,
                  enabled: !isItemBusy,
                  excludeSemantics: true,
                  label: isRecovered
                      ? '继续传输 ${item.displayTitle}'
                      : '重传 ${item.displayTitle}',
                  onTap: isItemBusy
                      ? null
                      : () => unawaited(_retrySingle(item.itemKey)),
                  child: SpringPressable(
                    key: ValueKey<String>(
                      'transfer_queue_retry_item_${item.itemKey}',
                    ),
                    onTap: isItemBusy
                        ? null
                        : () => unawaited(_retrySingle(item.itemKey)),
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      child: Center(
                        widthFactor: 1.0,
                        heightFactor: 1.0,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.accent.withValues(alpha: 0.14),
                            border: Border.all(
                              color: theme.accent.withValues(alpha: 0.4),
                              width: 0.7,
                            ),
                          ),
                          child: Text(
                            isRetrying
                                ? '处理中'
                                : (isRecovered ? '继续' : '重传'),
                            style: ThemeTypography.metaStyle(
                              color: theme.accent,
                              fontSize: 11.8,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (isRecovered) ...<Widget>[
                  const SizedBox(width: 4),
                  Semantics(
                    button: true,
                    enabled: !isItemBusy,
                    excludeSemantics: true,
                    label: '取消恢复 ${item.displayTitle}',
                    onTap: isItemBusy
                        ? null
                        : () => setState(() {
                            _armedCancelItemKey =
                                _armedCancelItemKey == item.itemKey
                                ? null
                                : item.itemKey;
                          }),
                    child: SpringPressable(
                      key: ValueKey<String>(
                        'transfer_queue_cancel_recovered_${item.itemKey}',
                      ),
                      onTap: isItemBusy
                          ? null
                          : () => setState(() {
                              _armedCancelItemKey =
                                  _armedCancelItemKey == item.itemKey
                                  ? null
                                  : item.itemKey;
                            }),
                      borderRadius: 999,
                      rippleColor: theme.dangerColor,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        child: Center(
                          widthFactor: 1.0,
                          heightFactor: 1.0,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.dangerColor.withValues(alpha: 0.12),
                              border: Border.all(
                                color: theme.dangerColor.withValues(alpha: 0.4),
                                width: 0.7,
                              ),
                            ),
                            child: Text(
                              isCancelling ? '取消中' : '取消',
                              style: ThemeTypography.metaStyle(
                                color: theme.dangerColor,
                                fontSize: 11.8,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ],
          ),
          if (isCancelArmed) ...<Widget>[
            const SizedBox(height: 8),
            Container(
              key: ValueKey<String>(
                'transfer_queue_cancel_confirm_${item.itemKey}',
              ),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: theme.surfaceSecondary,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: theme.dangerColor.withValues(alpha: 0.4),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    '停止「${item.displayTitle}」后续传输？已发送的内容不会被收回。',
                    style: ThemeTypography.editorialCaptionStyle(
                      color: theme.textSecondary,
                      fontSize: 11.8,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: <Widget>[
                      Semantics(
                        button: true,
                        excludeSemantics: true,
                        label: '返回',
                        onTap: () => setState(() => _armedCancelItemKey = null),
                        child: SpringPressable(
                          key: ValueKey<String>(
                            'transfer_queue_cancel_abort_${item.itemKey}',
                          ),
                          onTap: () =>
                              setState(() => _armedCancelItemKey = null),
                          borderRadius: 999,
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 44),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.cardSurfaceBg,
                              border: Border.all(color: theme.cardBorderColor),
                            ),
                            child: Text(
                              '返回',
                              style: ThemeTypography.metaStyle(
                                color: theme.textPrimary,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Semantics(
                        button: true,
                        excludeSemantics: true,
                        label: '确认取消该项传输',
                        onTap: () =>
                            unawaited(_cancelRecoveredSingle(item.itemKey)),
                        child: SpringPressable(
                          key: ValueKey<String>(
                            'transfer_queue_cancel_confirm_btn_${item.itemKey}',
                          ),
                          onTap: () =>
                              unawaited(_cancelRecoveredSingle(item.itemKey)),
                          borderRadius: 999,
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 44),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.dangerColor.withValues(alpha: 0.16),
                              border: Border.all(
                                color: theme.dangerColor.withValues(alpha: 0.45),
                              ),
                            ),
                            child: Text(
                              '确认取消',
                              style: ThemeTypography.metaStyle(
                                color: theme.dangerColor,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
