import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../services/guest_showcase_lock_controller.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../optical_surface_card.dart';
import '../spring_pressable.dart';

/// H1 同步批次整体状态（严格区分事实，绝不以本机发送完成冒充对端已保存）。
enum V124SyncBatchState {
  loading,
  unpaired,
  empty,
  waitingPeerDownload,
  transferring,
  sentWaitingAck,
  peerUnsupported,
  partialConfirmed,
  allConfirmed,
  peerDiskFull,
  localDiskFull,
  failed,
  revoked,
}

/// H1 单媒体组件类型。
enum V124SyncComponentKind { original, motion, voiceNote }

/// H1 单媒体组件状态。
enum V124SyncComponentStatus {
  unknown,
  waitingPeerDownload,
  transferring,
  sentWaitingAck,
  peerUnsupported,
  peerConfirmed,
  missingOnPeer,
  peerDiskFull,
  localDiskFull,
  failed,
}

/// H2 中断恢复队列状态。
enum V124RecoveryState {
  none,
  loading,
  resumable,
  restartRequired,
  sourceUnavailable,
  manifestReadFailed,
  cancelled,
  revoked,
}

/// H1 单组件不可变展示模型（纯视图输入，不含任何持久化或假数据）。
@immutable
class V124SyncComponentView {
  const V124SyncComponentView({
    required this.id,
    required this.kind,
    required this.status,
    this.transferredBytes,
    this.totalBytes,
    this.confirmedTimeLabel,
    this.errorReason,
    this.canSupplement = false,
  });

  final String id;
  final V124SyncComponentKind kind;
  final V124SyncComponentStatus status;
  final int? transferredBytes;
  final int? totalBytes;
  final String? confirmedTimeLabel;
  final String? errorReason;
  final bool canSupplement;

  String get kindLabel => switch (kind) {
    V124SyncComponentKind.original => '高清原图',
    V124SyncComponentKind.motion => '实况视频',
    V124SyncComponentKind.voiceNote => '独立留声',
  };

  String get statusLabel => switch (status) {
    V124SyncComponentStatus.unknown => '发送状态暂时未知',
    V124SyncComponentStatus.waitingPeerDownload => '等待对方下载原图',
    V124SyncComponentStatus.transferring => '正在发送',
    V124SyncComponentStatus.sentWaitingAck => '已发送，等待对方确认',
    V124SyncComponentStatus.peerUnsupported => '对方版本暂时无法确认保存',
    V124SyncComponentStatus.peerConfirmed =>
      confirmedTimeLabel != null && confirmedTimeLabel!.isNotEmpty
          ? '对方已保存 · $confirmedTimeLabel'
          : '对方已保存',
    V124SyncComponentStatus.missingOnPeer => '实况视频待补传',
    V124SyncComponentStatus.peerDiskFull => '对方空间不足',
    V124SyncComponentStatus.localDiskFull => '本机空间不足',
    V124SyncComponentStatus.failed =>
      errorReason != null && errorReason!.isNotEmpty
          ? '传输失败：$errorReason'
          : '传输失败',
  };

  String get sizeDetailLabel {
    if (totalBytes == null || totalBytes! <= 0) {
      return '大小暂时未知';
    }
    final total = _formatBytes(totalBytes!);
    if (status == V124SyncComponentStatus.transferring &&
        transferredBytes != null &&
        transferredBytes! >= 0) {
      final done = _formatBytes(math.min(transferredBytes!, totalBytes!));
      return '$done / $total';
    }
    return total;
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// H1 单张照片去重展示模型。
@immutable
class V124SyncPhotoView {
  const V124SyncPhotoView({
    required this.photoId,
    required this.displayName,
    required this.statusSummary,
    required this.components,
    this.stillOnlyNote,
    this.localOriginalAvailable = true,
  });

  final String photoId;
  final String displayName;
  final String statusSummary;
  final List<V124SyncComponentView> components;
  final String? stillOnlyNote;
  final bool localOriginalAvailable;
}

/// H1 按相册分组展示模型。
@immutable
class V124SyncAlbumGroupView {
  const V124SyncAlbumGroupView({
    required this.albumId,
    required this.albumTitle,
    required this.confirmedPhotoCount,
    required this.totalPhotoCount,
    required this.photos,
  });

  final String albumId;
  final String albumTitle;
  final int confirmedPhotoCount;
  final int totalPhotoCount;
  final List<V124SyncPhotoView> photos;
}

/// Per-device selector chip model for Sync Center receipt panel.
@immutable
class V124SyncDeviceTabView {
  const V124SyncDeviceTabView({
    required this.deviceId,
    required this.label,
    required this.confirmedCount,
    required this.totalCount,
    required this.isOnline,
  });

  final String deviceId;
  final String label;
  final int confirmedCount;
  final int totalCount;
  final bool isOnline;
}

/// H1 同步中心首屏与分层详情完整视图数据。
@immutable
class V124SyncReceiptViewData {
  const V124SyncReceiptViewData({
    required this.state,
    required this.connectionLine,
    required this.nextStepHint,
    required this.batchSummaryLine,
    this.confirmedPhotoCount = 0,
    this.totalPhotoCount = 0,
    this.missingMotionCount = 0,
    this.lastConfirmedTimeLabel,
    this.lastCheckStatusLine,
    this.scopeCaption,
    this.deviceTabs = const <V124SyncDeviceTabView>[],
    this.selectedDeviceId,
    this.isRealtimeConnected = false,
    this.canQueryPeer = false,
    this.canSupplementMissing = false,
    this.supplementLabel = '补传视频',
    this.albums = const <V124SyncAlbumGroupView>[],
  });

  final V124SyncBatchState state;
  final String connectionLine;
  final String nextStepHint;
  final String batchSummaryLine;
  final int confirmedPhotoCount;
  final int totalPhotoCount;
  final int missingMotionCount;
  final String? lastConfirmedTimeLabel;
  final String? lastCheckStatusLine;
  final String? scopeCaption;
  final List<V124SyncDeviceTabView> deviceTabs;
  final String? selectedDeviceId;
  final bool isRealtimeConnected;
  final bool canQueryPeer;
  final bool canSupplementMissing;
  final String supplementLabel;
  final List<V124SyncAlbumGroupView> albums;
}

/// H2 中断队列恢复条视图数据（严格绑定稳定 taskKey 与权限代次，防旧确认误操作新任务）。
@immutable
class V124SyncRecoveryViewData {
  const V124SyncRecoveryViewData({
    required this.taskKey,
    required this.state,
    required this.remainingPhotoCount,
    required this.headline,
    required this.detail,
    this.scopeVersion = 0,
    this.isActionInFlight = false,
    this.canContinue = false,
    this.canRestartFromZero = false,
    this.canReselectSource = false,
    this.canRetryLoad = false,
    this.canCancel = false,
  });

  final String taskKey;
  final V124RecoveryState state;
  final int remainingPhotoCount;
  final String headline;
  final String detail;
  final int scopeVersion;
  final bool isActionInFlight;
  final bool canContinue;
  final bool canRestartFromZero;
  final bool canReselectSource;
  final bool canRetryLoad;
  final bool canCancel;
}

/// A1 / A2 同步回执与中断恢复纯视图组件（支持相册 → 单张 → 组件字节详情分层展开）。
class V124SyncReceiptPanel extends StatefulWidget {
  const V124SyncReceiptPanel({
    super.key,
    required this.theme,
    required this.receipt,
    this.recovery,
    this.onQueryPeer,
    this.onSupplementMissing,
    this.onSupplementComponent,
    this.onContinueRecovery,
    this.onRestartRecovery,
    this.onReselectRecoverySource,
    this.onRetryLoadRecovery,
    this.onCancelRecovery,
    this.onCancelRecoveryTask,
    this.onRetrySync,
    this.onSelectDevice,
    this.initiallyExpandedAlbumIds = const <String>{},
    this.initiallyExpandedPhotoIds = const <String>{},
  });

  final AdaptivePhotoTheme theme;
  final V124SyncReceiptViewData receipt;
  final V124SyncRecoveryViewData? recovery;
  final VoidCallback? onQueryPeer;
  final VoidCallback? onSupplementMissing;
  final ValueChanged<V124SyncComponentView>? onSupplementComponent;
  final VoidCallback? onContinueRecovery;
  final VoidCallback? onRestartRecovery;
  final VoidCallback? onReselectRecoverySource;
  final VoidCallback? onRetryLoadRecovery;
  final VoidCallback? onCancelRecovery;
  final ValueChanged<String>? onCancelRecoveryTask;
  final VoidCallback? onRetrySync;
  final ValueChanged<String?>? onSelectDevice;
  final Set<String> initiallyExpandedAlbumIds;
  final Set<String> initiallyExpandedPhotoIds;

  @override
  State<V124SyncReceiptPanel> createState() => _V124SyncReceiptPanelState();
}

class _V124SyncReceiptPanelState extends State<V124SyncReceiptPanel> {
  late Set<String> _expandedAlbums;
  late Set<String> _expandedPhotos;
  String? _armedCancelTaskKey;
  int? _armedCancelScopeVersion;
  bool _cancelSubmitLocked = false;

  bool _isCancelArmedFor(V124SyncRecoveryViewData? recovery) {
    if (recovery == null || _cancelSubmitLocked) return false;
    if (widget.receipt.state == V124SyncBatchState.revoked) return false;
    if (recovery.state == V124RecoveryState.none ||
        recovery.state == V124RecoveryState.revoked ||
        recovery.state == V124RecoveryState.loading ||
        !recovery.canCancel ||
        recovery.isActionInFlight ||
        recovery.taskKey.isEmpty) {
      return false;
    }
    return _armedCancelTaskKey == recovery.taskKey &&
        _armedCancelScopeVersion == recovery.scopeVersion;
  }

  void _disarmCancelConfirm() {
    _armedCancelTaskKey = null;
    _armedCancelScopeVersion = null;
    _cancelSubmitLocked = false;
  }

  void _onGuestLockChanged() {
    if (!mounted) return;
    if (GuestShowcaseLockController.instance.locked) {
      _expandedAlbums.clear();
      _expandedPhotos.clear();
      _disarmCancelConfirm();
    }
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _expandedAlbums = Set<String>.from(widget.initiallyExpandedAlbumIds);
    _expandedPhotos = Set<String>.from(widget.initiallyExpandedPhotoIds);
    GuestShowcaseLockController.instance.addListener(_onGuestLockChanged);
  }

  @override
  void dispose() {
    GuestShowcaseLockController.instance.removeListener(_onGuestLockChanged);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant V124SyncReceiptPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextRecovery = widget.recovery;
    final prevRecovery = oldWidget.recovery;
    if (widget.receipt.state == V124SyncBatchState.revoked ||
        nextRecovery?.state == V124RecoveryState.revoked) {
      // 撤权后立即清空展开态与旧详情引用
      _expandedAlbums.clear();
      _expandedPhotos.clear();
      _disarmCancelConfirm();
      return;
    }
    if (nextRecovery == null ||
        nextRecovery.taskKey.isEmpty ||
        nextRecovery.taskKey != _armedCancelTaskKey ||
        nextRecovery.scopeVersion != _armedCancelScopeVersion ||
        !nextRecovery.canCancel ||
        nextRecovery.state == V124RecoveryState.none ||
        nextRecovery.state == V124RecoveryState.loading ||
        nextRecovery.state == V124RecoveryState.cancelled) {
      _disarmCancelConfirm();
    } else if (prevRecovery != null &&
        (prevRecovery.taskKey != nextRecovery.taskKey ||
            prevRecovery.scopeVersion != nextRecovery.scopeVersion ||
            (prevRecovery.isActionInFlight && !nextRecovery.isActionInFlight))) {
      _cancelSubmitLocked = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (GuestShowcaseLockController.instance.locked) {
      return const SizedBox.shrink();
    }
    final theme = widget.theme;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final receipt = widget.receipt;
    final recovery = widget.recovery;

    if (receipt.state == V124SyncBatchState.unpaired) {
      return OpticalSurfaceCard(
        key: const Key('v124_sync_unpaired_card'),
        theme: theme,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              '尚未连接伴侣设备',
              style: ThemeTypography.sectionHeadingStyle(
                color: theme.textPrimary,
                fontSize: 16,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '未配对时不展示伴侣同步进度。完成配对并开启共享相册后，可在此查看双方保存状态。',
              style: ThemeTypography.bodyStyle(
                color: theme.textSecondary,
                fontSize: 13.5,
              ),
            ),
          ],
        ),
      );
    }

    if (receipt.state == V124SyncBatchState.revoked) {
      // 撤权后严禁展示旧缩略图、旧相册名、旧照片标题与旧数量
      return OpticalSurfaceCard(
        key: const Key('v124_sync_revoked_card'),
        theme: theme,
        padding: const EdgeInsets.all(16),
        child: Semantics(
          liveRegion: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(
                    Icons.lock_outline_rounded,
                    size: 18,
                    color: theme.dangerColor,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '共享已撤销或配对已失效',
                      style: ThemeTypography.sectionHeadingStyle(
                        color: theme.textPrimary,
                        fontSize: 15.5,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '已停止相关传输并清除原有任务详情，不再显示原缩略图与历史标题。',
                style: ThemeTypography.bodyStyle(
                  color: theme.textSecondary,
                  fontSize: 13.5,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (recovery != null &&
            recovery.state != V124RecoveryState.none &&
            recovery.state != V124RecoveryState.revoked) ...<Widget>[
          _buildRecoveryCard(context, theme, recovery, reduceMotion),
          const SizedBox(height: 12),
        ],
        _buildReceiptHeaderCard(context, theme, receipt, reduceMotion),
        if (receipt.albums.isNotEmpty &&
            receipt.state != V124SyncBatchState.loading) ...<Widget>[
          const SizedBox(height: 12),
          for (var i = 0; i < receipt.albums.length; i++) ...<Widget>[
            if (i > 0) const SizedBox(height: 10),
            _buildAlbumGroupCard(
              context,
              theme,
              receipt.albums[i],
              reduceMotion,
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildRecoveryCard(
    BuildContext context,
    AdaptivePhotoTheme theme,
    V124SyncRecoveryViewData recovery,
    bool reduceMotion,
  ) {
    final Color toneColor = switch (recovery.state) {
      V124RecoveryState.manifestReadFailed ||
      V124RecoveryState.sourceUnavailable => theme.dangerColor,
      V124RecoveryState.restartRequired => theme.amberInk,
      V124RecoveryState.cancelled => theme.textSecondary,
      _ => theme.accent,
    };

    return OpticalSurfaceCard(
      key: const Key('v124_sync_recovery_card'),
      theme: theme,
      borderColor: toneColor.withValues(alpha: 0.45),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                recovery.state == V124RecoveryState.loading
                    ? Icons.hourglass_top_rounded
                    : Icons.history_rounded,
                size: 18,
                color: toneColor,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      recovery.headline,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: theme.textPrimary,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      recovery.detail,
                      style: ThemeTypography.bodyStyle(
                        color: theme.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (recovery.state != V124RecoveryState.loading) ...<Widget>[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                if (recovery.canContinue)
                  _V124ActionButton(
                    buttonKey: const Key('v124_recovery_continue_btn'),
                    theme: theme,
                    label: recovery.isActionInFlight ? '正在恢复…' : '继续传输',
                    primary: true,
                    enabled:
                        !recovery.isActionInFlight &&
                        widget.onContinueRecovery != null,
                    onTap: widget.onContinueRecovery,
                  ),
                if (recovery.canRestartFromZero)
                  _V124ActionButton(
                    buttonKey: const Key('v124_recovery_restart_btn'),
                    theme: theme,
                    label: recovery.isActionInFlight ? '正在重发…' : '重新发送',
                    primary: !recovery.canContinue,
                    enabled:
                        !recovery.isActionInFlight &&
                        widget.onRestartRecovery != null,
                    onTap: widget.onRestartRecovery,
                  ),
                if (recovery.canReselectSource)
                  _V124ActionButton(
                    buttonKey: const Key('v124_recovery_reselect_btn'),
                    theme: theme,
                    label: '重新选择照片',
                    primary: true,
                    enabled:
                        !recovery.isActionInFlight &&
                        widget.onReselectRecoverySource != null,
                    onTap: widget.onReselectRecoverySource,
                  ),
                if (recovery.canRetryLoad)
                  _V124ActionButton(
                    buttonKey: const Key('v124_recovery_retry_load_btn'),
                    theme: theme,
                    label: '重试读取记录',
                    primary: true,
                    enabled:
                        !recovery.isActionInFlight &&
                        widget.onRetryLoadRecovery != null,
                    onTap: widget.onRetryLoadRecovery,
                  ),
                if (recovery.canCancel)
                  _V124ActionButton(
                    buttonKey: const Key('v124_recovery_cancel_trigger_btn'),
                    theme: theme,
                    label: '取消剩余传输',
                    destructive: true,
                    enabled:
                        !recovery.isActionInFlight &&
                        !_cancelSubmitLocked &&
                        recovery.taskKey.isNotEmpty,
                    onTap: () {
                      setState(() {
                        if (_isCancelArmedFor(recovery)) {
                          _disarmCancelConfirm();
                        } else {
                          _armedCancelTaskKey = recovery.taskKey;
                          _armedCancelScopeVersion = recovery.scopeVersion;
                          _cancelSubmitLocked = false;
                        }
                      });
                    },
                  ),
              ],
            ),
            if (recovery.canCancel) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                '停止后续传输，已发送的内容不会被收回。',
                style: ThemeTypography.editorialCaptionStyle(
                  color: theme.textSecondary,
                  fontSize: 12,
                ),
              ),
            ],
            if (reduceMotion)
              if (_isCancelArmedFor(recovery))
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: _buildCancelConfirmBox(theme, recovery),
                )
              else
                const SizedBox.shrink()
            else
              AnimatedSize(
                duration: AppMotion.quickSwitch,
                curve: AppMotion.switchCurve,
                child: _isCancelArmedFor(recovery)
                    ? Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: _buildCancelConfirmBox(theme, recovery),
                      )
                    : const SizedBox.shrink(),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildCancelConfirmBox(
    AdaptivePhotoTheme theme,
    V124SyncRecoveryViewData recovery,
  ) {
    return Container(
      key: const Key('v124_recovery_cancel_confirm_box'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.surfaceSecondary,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: theme.dangerColor.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '确认停止剩余任务？',
            style: ThemeTypography.sectionHeadingStyle(
              color: theme.textPrimary,
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '已发送的内容不会从对方设备移除，仅停止尚未开始的后续传输并清理本次独占临时数据。',
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.textSecondary,
              fontSize: 12.5,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              _V124ActionButton(
                buttonKey: const Key('v124_recovery_cancel_back_btn'),
                theme: theme,
                label: '返回',
                onTap: () => setState(_disarmCancelConfirm),
              ),
              _V124ActionButton(
                buttonKey: const Key('v124_recovery_cancel_confirm_btn'),
                theme: theme,
                label: '确认取消后续传输',
                destructive: true,
                enabled:
                    _isCancelArmedFor(recovery) &&
                    (widget.onCancelRecoveryTask != null ||
                        widget.onCancelRecovery != null),
                onTap: () {
                  if (!_isCancelArmedFor(recovery)) return;
                  final confirmedTaskKey = recovery.taskKey;
                  setState(() {
                    _armedCancelTaskKey = null;
                    _armedCancelScopeVersion = null;
                    _cancelSubmitLocked = true;
                  });
                  if (widget.onCancelRecoveryTask != null) {
                    widget.onCancelRecoveryTask!(confirmedTaskKey);
                  } else {
                    widget.onCancelRecovery?.call();
                  }
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildReceiptHeaderCard(
    BuildContext context,
    AdaptivePhotoTheme theme,
    V124SyncReceiptViewData receipt,
    bool reduceMotion,
  ) {
    final Color badgeColor = switch (receipt.state) {
      V124SyncBatchState.allConfirmed => theme.successColor,
      V124SyncBatchState.peerDiskFull ||
      V124SyncBatchState.localDiskFull ||
      V124SyncBatchState.failed => theme.dangerColor,
      V124SyncBatchState.partialConfirmed ||
      V124SyncBatchState.peerUnsupported ||
      V124SyncBatchState.sentWaitingAck => theme.amberInk,
      _ => theme.accent,
    };

    return OpticalSurfaceCard(
      key: const Key('v124_sync_receipt_header_card'),
      theme: theme,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                width: 10,
                height: 10,
                margin: const EdgeInsets.only(top: 5),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: badgeColor,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      receipt.connectionLine,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: theme.textPrimary,
                        fontSize: 16,
                      ),
                    ),
                    if (receipt.scopeCaption != null &&
                        receipt.scopeCaption!.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 3),
                      Text(
                        receipt.scopeCaption!,
                        key: const Key('v124_sync_scope_caption'),
                        style: ThemeTypography.editorialCaptionStyle(
                          color: theme.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ],
                    const SizedBox(height: 4),
                    Text(
                      receipt.nextStepHint,
                      style: ThemeTypography.bodyStyle(
                        color: theme.textSecondary,
                        fontSize: 13.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (receipt.deviceTabs.isNotEmpty &&
              widget.onSelectDevice != null) ...<Widget>[
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  _V124ActionButton(
                    buttonKey: const Key('v124_sync_device_tab_all'),
                    theme: theme,
                    label: '全部设备',
                    primary: receipt.selectedDeviceId == null,
                    onTap: () => widget.onSelectDevice!(null),
                  ),
                  for (final tab in receipt.deviceTabs) ...<Widget>[
                    const SizedBox(width: 8),
                    _V124ActionButton(
                      buttonKey: ValueKey<String>(
                        'v124_sync_device_tab_${tab.deviceId}',
                      ),
                      theme: theme,
                      label:
                          '${tab.label} ${tab.confirmedCount}/${tab.totalCount}${tab.isOnline ? ' · 在线' : ' · 离线'}',
                      primary: receipt.selectedDeviceId == tab.deviceId,
                      onTap: () => widget.onSelectDevice!(tab.deviceId),
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: theme.surfaceSecondary,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: theme.cardBorderColor),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  receipt.batchSummaryLine,
                  key: const Key('v124_sync_batch_summary_text'),
                  style: ThemeTypography.numeralStyle(
                    color: theme.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (receipt.lastConfirmedTimeLabel != null &&
                    receipt.lastConfirmedTimeLabel!.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(
                    '历史确认时间：${receipt.lastConfirmedTimeLabel}',
                    key: const Key('v124_sync_history_confirmed_time'),
                    style: ThemeTypography.monoMetaStyle(
                      color: theme.textSecondary,
                      fontSize: 11.5,
                    ),
                  ),
                ],
                if (receipt.lastCheckStatusLine != null &&
                    receipt.lastCheckStatusLine!.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 3),
                  Text(
                    receipt.lastCheckStatusLine!,
                    key: const Key('v124_sync_last_check_status'),
                    style: ThemeTypography.editorialCaptionStyle(
                      color: theme.textSecondary,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (receipt.canQueryPeer ||
              receipt.canSupplementMissing ||
              (receipt.state == V124SyncBatchState.failed &&
                  widget.onRetrySync != null)) ...<Widget>[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                if (receipt.canSupplementMissing &&
                    receipt.state != V124SyncBatchState.peerUnsupported)
                  _V124ActionButton(
                    buttonKey: const Key('v124_sync_supplement_btn'),
                    theme: theme,
                    label: receipt.supplementLabel,
                    primary: true,
                    enabled: widget.onSupplementMissing != null,
                    onTap: widget.onSupplementMissing,
                  ),
                if (receipt.canQueryPeer &&
                    receipt.state != V124SyncBatchState.peerUnsupported)
                  _V124ActionButton(
                    buttonKey: const Key('v124_sync_query_peer_btn'),
                    theme: theme,
                    label: '查询对方保存状态',
                    primary: !receipt.canSupplementMissing,
                    enabled: widget.onQueryPeer != null,
                    onTap: widget.onQueryPeer,
                  ),
                if (receipt.state == V124SyncBatchState.failed &&
                    widget.onRetrySync != null)
                  _V124ActionButton(
                    buttonKey: const Key('v124_sync_retry_btn'),
                    theme: theme,
                    label: '重试',
                    primary: true,
                    onTap: widget.onRetrySync,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAlbumGroupCard(
    BuildContext context,
    AdaptivePhotoTheme theme,
    V124SyncAlbumGroupView album,
    bool reduceMotion,
  ) {
    final bool expanded = _expandedAlbums.contains(album.albumId);
    return OpticalSurfaceCard(
      key: ValueKey<String>('v124_sync_album_${album.albumId}'),
      theme: theme,
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Semantics(
            button: true,
            excludeSemantics: true,
            label:
                '${album.albumTitle}，对方已保存 ${album.confirmedPhotoCount}/${album.totalPhotoCount} 张，${expanded ? '点击收起' : '点击展开照片详情'}',
            onTap: () {
              setState(() {
                if (expanded) {
                  _expandedAlbums.remove(album.albumId);
                } else {
                  _expandedAlbums.add(album.albumId);
                }
              });
            },
            child: SpringPressable(
              key: ValueKey<String>('v124_sync_album_toggle_${album.albumId}'),
              onTap: () {
                setState(() {
                  if (expanded) {
                    _expandedAlbums.remove(album.albumId);
                  } else {
                    _expandedAlbums.add(album.albumId);
                  }
                });
              },
              borderRadius: theme.cardRadius,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: AppTheme.minTapTarget),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              album.albumTitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.sectionHeadingStyle(
                                color: theme.textPrimary,
                                fontSize: 15,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '已确认 ${album.confirmedPhotoCount}/${album.totalPhotoCount} 张',
                              style: ThemeTypography.monoMetaStyle(
                                color: theme.textSecondary,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(
                        expanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        color: theme.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (reduceMotion)
            if (expanded)
              _buildExpandedAlbumPhotos(context, theme, album, reduceMotion)
            else
              const SizedBox.shrink()
          else
            AnimatedSize(
              duration: AppMotion.quickSwitch,
              curve: AppMotion.switchCurve,
              child: expanded
                  ? _buildExpandedAlbumPhotos(
                      context,
                      theme,
                      album,
                      reduceMotion,
                    )
                  : const SizedBox.shrink(),
            ),
        ],
      ),
    );
  }

  Widget _buildExpandedAlbumPhotos(
    BuildContext context,
    AdaptivePhotoTheme theme,
    V124SyncAlbumGroupView album,
    bool reduceMotion,
  ) {
    final photos = album.photos;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Divider(height: 1, color: theme.dividerColor),
          const SizedBox(height: 8),
          if (photos.length > 8)
            SizedBox(
              height: 360,
              child: ListView.builder(
                key: ValueKey<String>(
                  'v124_sync_album_lazy_list_${album.albumId}',
                ),
                itemCount: photos.length,
                itemBuilder: (context, index) => _buildPhotoRow(
                  context,
                  theme,
                  photos[index],
                  reduceMotion,
                ),
              ),
            )
          else
            for (final photo in photos)
              _buildPhotoRow(context, theme, photo, reduceMotion),
        ],
      ),
    );
  }

  Widget _buildPhotoRow(
    BuildContext context,
    AdaptivePhotoTheme theme,
    V124SyncPhotoView photo,
    bool reduceMotion,
  ) {
    final bool expanded = _expandedPhotos.contains(photo.photoId);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        decoration: BoxDecoration(
          color: theme.surfaceSecondary,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: theme.cardBorderColor),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Semantics(
              button: true,
              excludeSemantics: true,
              label:
                  '${photo.displayName}，${photo.statusSummary}，${expanded ? '收起文件组件详情' : '展开文件组件详情'}',
              onTap: () {
                setState(() {
                  if (expanded) {
                    _expandedPhotos.remove(photo.photoId);
                  } else {
                    _expandedPhotos.add(photo.photoId);
                  }
                });
              },
              child: SpringPressable(
                key: ValueKey<String>(
                  'v124_sync_photo_toggle_${photo.photoId}',
                ),
                onTap: () {
                  setState(() {
                    if (expanded) {
                      _expandedPhotos.remove(photo.photoId);
                    } else {
                      _expandedPhotos.add(photo.photoId);
                    }
                  });
                },
                borderRadius: 12,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: AppTheme.minTapTarget,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                photo.displayName,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.bodyStyle(
                                  color: theme.textPrimary,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                photo.statusSummary,
                                style: ThemeTypography.editorialCaptionStyle(
                                  color: theme.textSecondary,
                                  fontSize: 12.2,
                                ),
                              ),
                              if (photo.stillOnlyNote != null &&
                                  photo.stillOnlyNote!.isNotEmpty) ...<Widget>[
                                const SizedBox(height: 2),
                                Text(
                                  photo.stillOnlyNote!,
                                  style: ThemeTypography.monoMetaStyle(
                                    color: theme.amberInk,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Icon(
                          expanded ? Icons.expand_less : Icons.expand_more,
                          size: 20,
                          color: theme.textSecondary,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (reduceMotion)
              if (expanded)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Divider(height: 1, color: theme.dividerColor),
                      const SizedBox(height: 8),
                      for (final comp in photo.components)
                        _buildComponentTile(theme, comp),
                    ],
                  ),
                )
              else
                const SizedBox.shrink()
            else
              AnimatedSize(
                duration: AppMotion.quickSwitch,
                curve: AppMotion.switchCurve,
                child: expanded
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Divider(height: 1, color: theme.dividerColor),
                            const SizedBox(height: 8),
                            for (final comp in photo.components)
                              _buildComponentTile(theme, comp),
                          ],
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildComponentTile(
    AdaptivePhotoTheme theme,
    V124SyncComponentView comp,
  ) {
    final bool showProgress =
        comp.status == V124SyncComponentStatus.transferring &&
        comp.totalBytes != null &&
        comp.totalBytes! > 0 &&
        comp.transferredBytes != null;
    final double ratio = showProgress
        ? (comp.transferredBytes! / comp.totalBytes!).clamp(0.0, 1.0)
        : 0.0;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: <Widget>[
              Text(
                comp.kindLabel,
                style: ThemeTypography.bodyStyle(
                  color: theme.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
              Text(
                comp.sizeDetailLabel,
                style: ThemeTypography.monoMetaStyle(
                  color: theme.textSecondary,
                  fontSize: 11.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            comp.statusLabel,
            style: ThemeTypography.editorialCaptionStyle(
              color: comp.status == V124SyncComponentStatus.peerConfirmed
                  ? theme.successColor
                  : (comp.status == V124SyncComponentStatus.failed ||
                        comp.status == V124SyncComponentStatus.peerDiskFull ||
                        comp.status == V124SyncComponentStatus.localDiskFull)
                  ? theme.dangerColor
                  : theme.textSecondary,
              fontSize: 12,
            ),
          ),
          if (showProgress) ...<Widget>[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: ratio,
                minHeight: 4,
                backgroundColor: theme.dividerColor,
                valueColor: AlwaysStoppedAnimation<Color>(theme.accent),
              ),
            ),
          ],
          if (comp.canSupplement &&
              widget.onSupplementComponent != null) ...<Widget>[
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: _V124ActionButton(
                buttonKey: ValueKey<String>(
                  'v124_sync_comp_supplement_${comp.id}',
                ),
                theme: theme,
                label: comp.kind == V124SyncComponentKind.motion
                    ? '补传视频'
                    : '补传${comp.kindLabel}',
                onTap: () => widget.onSupplementComponent?.call(comp),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 统一风格的高可读按钮（严格保证 >= 48dp 触控热区与可触发语义动作）。
class _V124ActionButton extends StatelessWidget {
  const _V124ActionButton({
    required this.buttonKey,
    required this.theme,
    required this.label,
    required this.onTap,
    this.primary = false,
    this.destructive = false,
    this.enabled = true,
  });

  final Key buttonKey;
  final AdaptivePhotoTheme theme;
  final String label;
  final VoidCallback? onTap;
  final bool primary;
  final bool destructive;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final bool canTap = enabled && onTap != null;
    final Color bg = !canTap
        ? theme.surfaceSecondary
        : destructive
        ? theme.dangerColor.withValues(alpha: theme.isLight ? 0.14 : 0.24)
        : primary
        ? theme.controlActiveBg
        : theme.cardSurfaceBg;
    final Color fg = !canTap
        ? theme.textSecondary
        : destructive
        ? theme.dangerColor
        : primary
        ? theme.controlActiveFg
        : theme.textPrimary;
    final Color border = !canTap
        ? theme.cardBorderColor
        : destructive
        ? theme.dangerColor.withValues(alpha: 0.45)
        : primary
        ? theme.controlActiveBg
        : theme.cardBorderColor;

    return Semantics(
      button: true,
      enabled: canTap,
      label: label,
      excludeSemantics: true,
      onTap: canTap ? onTap : null,
      child: SpringPressable(
        key: buttonKey,
        onTap: canTap ? onTap : null,
        borderRadius: theme.controlPillRadius,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppTheme.minTapTarget,
            minWidth: AppTheme.minTapTarget,
          ),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(theme.controlPillRadius),
              border: Border.all(color: border),
            ),
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: ThemeTypography.bodyStyle(
                color: fg,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
