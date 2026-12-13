import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/sync/couple_space_store.dart';
import '../services/sync/sync_transfer_queue_models.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'gallery_modal_sheet.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';

/// F-05 顶栏可视化局域网传输队列面板：
/// - 实时展示整体进度（如 `18/40`）与滑动窗口网速；
/// - 标明断点续传已续字节，失败单张提供 >= 44dp 热区一键重传，支持重传全部；
/// - 严格使用 `ListView.builder`（0 `shrinkWrap: true`）与通俗大白话文案。
Future<void> showSyncTransferQueueSheet(
  BuildContext context, {
  required CoupleSpaceStore store,
  required AdaptivePhotoTheme theme,
}) {
  V3HapticsBridge.trigger('light_tap');
  return showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    sheetKey: const Key('sync_transfer_queue_sheet'),
    title: '照片与声音传输队列',
    maxHeightFactor: 0.78,
    builder: (sheetCtx) {
      return _SyncTransferQueueBody(store: store, theme: theme);
    },
  );
}

class _SyncTransferQueueBody extends StatefulWidget {
  const _SyncTransferQueueBody({
    required this.store,
    required this.theme,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;

  @override
  State<_SyncTransferQueueBody> createState() => _SyncTransferQueueBodyState();
}

class _SyncTransferQueueBodyState extends State<_SyncTransferQueueBody> {
  final Set<String> _retryingKeys = <String>{};
  bool _retryingAll = false;

  Future<void> _retrySingle(String itemKey) async {
    if (_retryingKeys.contains(itemKey)) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() => _retryingKeys.add(itemKey));
    try {
      await widget.store.retryTransferQueueItem(itemKey);
    } finally {
      if (mounted) {
        setState(() => _retryingKeys.remove(itemKey));
      }
    }
  }

  Future<void> _retryAllFailed() async {
    if (_retryingAll) return;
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
    final maxBodyHeight = (MediaQuery.sizeOf(context).height * 0.56).clamp(
      240.0,
      460.0,
    );

    return ValueListenableBuilder<SyncTransferQueueSnapshot>(
      valueListenable: widget.store.transferQueueListenable,
      builder: (context, snapshot, _) {
        final hasCompleted = snapshot.completedCount > 0;
        final connectionBanner = snapshot.autoConnectedViaLan
            ? '同 Wi-Fi / 热点免扫码已自动连线 · 支持断点续传'
            : (snapshot.autoDiscoveryActive
                  ? '正在同 Wi-Fi / 热点自动寻找伴侣设备…'
                  : '连上同一 Wi-Fi 或个人热点后将自动恢复续传');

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
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                snapshot.hasItems
                                    ? '已完成 ${snapshot.formattedProgressLabel}'
                                    : '当前队列已全部传完',
                                key: const Key('transfer_queue_progress_text'),
                                style: ThemeTypography.sectionHeadingStyle(
                                  color: theme.textPrimary,
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                connectionBanner,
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
                        if (snapshot.formattedSpeedLabel.isNotEmpty) ...<Widget>[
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
                    if (snapshot.hasItems) ...<Widget>[
                      const SizedBox(height: 10),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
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
                child: snapshot.items.isEmpty
                    ? Center(
                        child: Text(
                          '暂无正在传输的照片或声音，新增照片后会自动同步到对方手机',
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
                        itemCount: snapshot.items.length,
                        itemBuilder: (context, index) {
                          final item = snapshot.items[index];
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _buildItemRow(theme, item),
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

  Widget _buildItemRow(AdaptivePhotoTheme theme, SyncTransferQueueItem item) {
    final isFailed = item.status == SyncTransferItemStatus.failed;
    final isCompleted = item.status == SyncTransferItemStatus.completed;
    final isRetrying = _retryingKeys.contains(item.itemKey);

    final statusIcon = switch (item.status) {
      SyncTransferItemStatus.completed => Icons.check_circle_rounded,
      SyncTransferItemStatus.failed => Icons.error_outline_rounded,
      SyncTransferItemStatus.transferring => Icons.sync_rounded,
      SyncTransferItemStatus.queued => Icons.schedule_rounded,
    };
    final statusColor = switch (item.status) {
      SyncTransferItemStatus.completed => theme.successColor,
      SyncTransferItemStatus.failed => theme.dangerColor,
      SyncTransferItemStatus.transferring => theme.accent,
      SyncTransferItemStatus.queued => theme.textSecondary,
    };

    final sizeText = item.totalBytes > 0
        ? '${SyncTransferQueueTracker.formatBytes(item.transferredBytes)} / ${SyncTransferQueueTracker.formatBytes(item.totalBytes)}'
        : (isCompleted ? '已完成' : '准备中');
    final resumeBadge = item.isResumed
        ? ' · 断点续传(已续 ${SyncTransferQueueTracker.formatBytes(item.resumedFromBytes)})'
        : '';

    return OpticalSurfaceCard(
      theme: theme,
      borderRadius: 14,
      compact: true,
      suppressShadow: true,
      color: theme.cardSurfaceBg,
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      child: Row(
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
                  '${item.tierLabel} · ${item.directionLabel} · $sizeText$resumeBadge',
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
              label: '重传 ${item.displayTitle}',
              child: SpringPressable(
                key: ValueKey<String>(
                  'transfer_queue_retry_item_${item.itemKey}',
                ),
                onTap: isRetrying
                    ? null
                    : () => unawaited(_retrySingle(item.itemKey)),
                borderRadius: 999,
                rippleColor: theme.accent,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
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
                        isRetrying ? '重传中' : '重传',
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
          ],
        ],
      ),
    );
  }
}
