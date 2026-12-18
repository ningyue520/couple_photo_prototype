import 'package:material_ui/material_ui.dart';

import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../optical_surface_card.dart';
import '../spring_pressable.dart';

/// H4 导入失败项原因归类。
enum V124ImportFailureReason {
  fileUnreadable,
  diskFull,
  permissionChanged,
  unknown,
}

/// H4 单条导入失败项展示模型。
@immutable
class V124ImportFailureItem {
  const V124ImportFailureItem({
    required this.itemId,
    required this.displayName,
    required this.reason,
    this.detailText,
    this.requiresReselect = false,
  });

  final String itemId;
  final String displayName;
  final V124ImportFailureReason reason;
  final String? detailText;
  final bool requiresReselect;

  String get reasonLabel => switch (reason) {
    V124ImportFailureReason.fileUnreadable => '文件不可读',
    V124ImportFailureReason.diskFull => '存储空间不足',
    V124ImportFailureReason.permissionChanged => '相册读取权限变化',
    V124ImportFailureReason.unknown => '暂时无法导入（可重试）',
  };
}

/// H4 导入报告结果模型（严格满足数量守恒：imported + skipped + failed + duplicatePending + cancelled + pending == selectedCount）。
@immutable
class V124ImportReportViewData {
  const V124ImportReportViewData({
    required this.selectedCount,
    required this.importedCount,
    required this.skippedCount,
    required this.failedCount,
    this.duplicatePendingCount = 0,
    this.cancelledCount = 0,
    this.pendingCount = 0,
    this.alreadyAssignedToAlbum = false,
    this.isRetrying = false,
    this.failureItems = const <V124ImportFailureItem>[],
  });

  final int selectedCount;
  final int importedCount;
  final int skippedCount;
  final int failedCount;
  final int duplicatePendingCount;
  final int cancelledCount;
  final int pendingCount;
  final bool alreadyAssignedToAlbum;
  final bool isRetrying;
  final List<V124ImportFailureItem> failureItems;

  bool get isCountConserved =>
      importedCount +
          skippedCount +
          failedCount +
          duplicatePendingCount +
          cancelledCount +
          pendingCount ==
      selectedCount;

  bool get hasSourceAuthExpired =>
      failureItems.any((e) => e.requiresReselect);

  String get summaryLine =>
      '已导入 $importedCount 张 · 跳过 $skippedCount 张 · 失败 $failedCount 张';

  String get organizeCtaLabel =>
      alreadyAssignedToAlbum ? '继续整理这次导入' : '整理这次导入';
}

/// H4 按拍摄日期分组的待整理组模型。
@immutable
class V124TriageDateGroup {
  const V124TriageDateGroup({
    required this.dateKey,
    required this.dateTitle,
    required this.visibleCount,
    required this.selectedCount,
    required this.doneCount,
    this.isCompleted = false,
  });

  final String dateKey;
  final String dateTitle;
  final int visibleCount;
  final int selectedCount;
  final int doneCount;
  final bool isCompleted;

  bool get isAllVisibleSelected =>
      visibleCount > 0 && selectedCount >= visibleCount;
}

/// H4 归入共享相册前的影响预览。
@immutable
class V124AlbumAssignImpactPreview {
  const V124AlbumAssignImpactPreview({
    required this.targetAlbumTitle,
    required this.selectedPhotoCount,
    required this.isSharedAlbum,
    this.newVisiblePartnerLabel,
    this.newlySharedPhotoCount = 0,
    this.canVerifySharingScope = true,
  });

  final String targetAlbumTitle;
  final int selectedPhotoCount;
  final bool isSharedAlbum;
  final String? newVisiblePartnerLabel;
  final int newlySharedPhotoCount;
  final bool canVerifySharingScope;
}

/// H4 整理批次整体状态。
enum V124TriageBatchStatus { loading, active, empty, revoked, loadFailed }

/// H4 待整理与批量操作完整视图数据。
@immutable
class V124TriageBatchViewData {
  const V124TriageBatchViewData({
    required this.status,
    this.batchTitle = '最近一次导入',
    this.totalInBatch = 0,
    this.completedInBatch = 0,
    this.totalSelectedCount = 0,
    this.hiddenSelectedCount = 0,
    this.canUndoLastMark = false,
    this.dateGroups = const <V124TriageDateGroup>[],
    this.assignPreview,
    this.errorText,
  });

  final V124TriageBatchStatus status;
  final String batchTitle;
  final int totalInBatch;
  final int completedInBatch;
  final int totalSelectedCount;
  final int hiddenSelectedCount;
  final bool canUndoLastMark;
  final List<V124TriageDateGroup> dateGroups;
  final V124AlbumAssignImpactPreview? assignPreview;
  final String? errorText;
}

/// A5 导入结果报告、失败项单独重试与最近导入待整理纯视图组件。
class V124ImportTriagePanel extends StatefulWidget {
  const V124ImportTriagePanel({
    super.key,
    required this.theme,
    this.importReport,
    this.triageBatch,
    this.onRetryFailedOnly,
    this.onReselectExpiredSources,
    this.onStartOrganize,
    this.onToggleDateSelectAll,
    this.onMarkDateDone,
    this.onUndoMarkDone,
    this.onConfirmAssignAlbum,
    this.onRetryLoadBatch,
    this.initiallyShowFailures = false,
  });

  final AdaptivePhotoTheme theme;
  final V124ImportReportViewData? importReport;
  final V124TriageBatchViewData? triageBatch;
  final VoidCallback? onRetryFailedOnly;
  final VoidCallback? onReselectExpiredSources;
  final VoidCallback? onStartOrganize;
  final ValueChanged<String>? onToggleDateSelectAll;
  final ValueChanged<String>? onMarkDateDone;
  final VoidCallback? onUndoMarkDone;
  final VoidCallback? onConfirmAssignAlbum;
  final VoidCallback? onRetryLoadBatch;
  final bool initiallyShowFailures;

  @override
  State<V124ImportTriagePanel> createState() => _V124ImportTriagePanelState();
}

class _V124ImportTriagePanelState extends State<V124ImportTriagePanel> {
  late bool _showFailures;

  @override
  void initState() {
    super.initState();
    _showFailures = widget.initiallyShowFailures;
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final report = widget.importReport;
    final batch = widget.triageBatch;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (report != null) ...<Widget>[
          _buildImportReportCard(theme, report, reduceMotion),
          const SizedBox(height: 12),
        ],
        if (batch != null) _buildTriageBatchSection(theme, batch),
      ],
    );
  }

  Widget _buildImportReportCard(
    AdaptivePhotoTheme theme,
    V124ImportReportViewData report,
    bool reduceMotion,
  ) {
    return OpticalSurfaceCard(
      key: const Key('v124_import_report_card'),
      theme: theme,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '本次导入报告（共选 ${report.selectedCount} 张）',
            style: ThemeTypography.sectionHeadingStyle(
              color: theme.textPrimary,
              fontSize: 15.5,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            report.summaryLine,
            key: const Key('v124_import_summary_text'),
            style: ThemeTypography.numeralStyle(
              color: theme.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (report.duplicatePendingCount > 0) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              '另有 ${report.duplicatePendingCount} 张重复候选待确认（未计入已跳过）',
              key: const Key('v124_import_duplicate_pending_text'),
              style: ThemeTypography.editorialCaptionStyle(
                color: theme.amberInk,
                fontSize: 12.5,
              ),
            ),
          ],
          if (report.cancelledCount > 0 || report.pendingCount > 0) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              '已取消 ${report.cancelledCount} 张 · 待处理 ${report.pendingCount} 张',
              style: ThemeTypography.monoMetaStyle(
                color: theme.textSecondary,
                fontSize: 12,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              if (report.importedCount > 0 && widget.onStartOrganize != null)
                _buildPillButton(
                  buttonKey: const Key('v124_import_organize_btn'),
                  theme: theme,
                  label: report.organizeCtaLabel,
                  primary: true,
                  enabled: !report.isRetrying,
                  onTap: widget.onStartOrganize,
                ),
              if (report.failedCount > 0) ...<Widget>[
                _buildPillButton(
                  buttonKey: const Key('v124_import_toggle_failures_btn'),
                  theme: theme,
                  label: _showFailures ? '收起失败原因' : '查看失败原因',
                  primary: false,
                  enabled: true,
                  onTap: () => setState(() => _showFailures = !_showFailures),
                ),
                if (report.hasSourceAuthExpired &&
                    widget.onReselectExpiredSources != null)
                  _buildPillButton(
                    buttonKey: const Key('v124_import_reselect_btn'),
                    theme: theme,
                    label: '重新选择失效项',
                    primary: false,
                    enabled: !report.isRetrying,
                    onTap: widget.onReselectExpiredSources,
                  )
                else if (widget.onRetryFailedOnly != null)
                  _buildPillButton(
                    buttonKey: const Key('v124_import_retry_failed_btn'),
                    theme: theme,
                    label: report.isRetrying
                        ? '正在重试…'
                        : '重试 ${report.failedCount} 张',
                    primary: report.importedCount == 0,
                    enabled: !report.isRetrying,
                    onTap: widget.onRetryFailedOnly,
                  ),
              ],
            ],
          ),
          if (reduceMotion)
            if (_showFailures && report.failureItems.isNotEmpty)
              _buildFailureList(theme, report)
            else
              const SizedBox.shrink()
          else
            AnimatedSize(
              duration: AppMotion.quickSwitch,
              curve: AppMotion.switchCurve,
              child: _showFailures && report.failureItems.isNotEmpty
                  ? _buildFailureList(theme, report)
                  : const SizedBox.shrink(),
            ),
        ],
      ),
    );
  }

  Widget _buildFailureList(
    AdaptivePhotoTheme theme,
    V124ImportReportViewData report,
  ) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Container(
        key: const Key('v124_import_failure_list'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: theme.surfaceSecondary,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: theme.cardBorderColor),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (var i = 0; i < report.failureItems.length; i++) ...<Widget>[
              if (i > 0) Divider(height: 12, color: theme.dividerColor),
              Text(
                report.failureItems[i].displayName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.bodyStyle(
                  color: theme.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                report.failureItems[i].detailText != null &&
                        report.failureItems[i].detailText!.isNotEmpty
                    ? '${report.failureItems[i].reasonLabel} · ${report.failureItems[i].detailText}'
                    : report.failureItems[i].reasonLabel,
                style: ThemeTypography.editorialCaptionStyle(
                  color: theme.dangerColor,
                  fontSize: 12.2,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTriageBatchSection(
    AdaptivePhotoTheme theme,
    V124TriageBatchViewData batch,
  ) {
    if (batch.status == V124TriageBatchStatus.loading) {
      return OpticalSurfaceCard(
        key: const Key('v124_triage_loading_card'),
        theme: theme,
        padding: const EdgeInsets.all(16),
        child: Text(
          '正在恢复上次导入整理进度…',
          style: ThemeTypography.bodyStyle(
            color: theme.textSecondary,
            fontSize: 14,
          ),
        ),
      );
    }

    if (batch.status == V124TriageBatchStatus.revoked) {
      return OpticalSurfaceCard(
        key: const Key('v124_triage_revoked_card'),
        theme: theme,
        padding: const EdgeInsets.all(16),
        child: Text(
          '该批次涉及的照片已移出公开图库或权限失效，待整理记录已清除。',
          style: ThemeTypography.bodyStyle(
            color: theme.textSecondary,
            fontSize: 13.5,
          ),
        ),
      );
    }

    if (batch.status == V124TriageBatchStatus.loadFailed) {
      return OpticalSurfaceCard(
        key: const Key('v124_triage_error_card'),
        theme: theme,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              batch.errorText ?? '待整理进度读取失败，原照片不受影响。',
              style: ThemeTypography.bodyStyle(
                color: theme.dangerColor,
                fontSize: 13.5,
              ),
            ),
            if (widget.onRetryLoadBatch != null) ...<Widget>[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: _buildPillButton(
                  buttonKey: const Key('v124_triage_retry_load_btn'),
                  theme: theme,
                  label: '重试读取',
                  primary: true,
                  enabled: true,
                  onTap: widget.onRetryLoadBatch,
                ),
              ),
            ],
          ],
        ),
      );
    }

    if (batch.status == V124TriageBatchStatus.empty) {
      return OpticalSurfaceCard(
        key: const Key('v124_triage_empty_card'),
        theme: theme,
        padding: const EdgeInsets.all(16),
        child: Text(
          '最近导入的照片已整理完成。旧相册历史照片不会自动变成积压任务。',
          style: ThemeTypography.bodyStyle(
            color: theme.textSecondary,
            fontSize: 13.5,
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        OpticalSurfaceCard(
          key: const Key('v124_triage_active_card'),
          theme: theme,
          padding: const EdgeInsets.all(16),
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
                    batch.batchTitle,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: 15.5,
                    ),
                  ),
                  Text(
                    '已整理 ${batch.completedInBatch}/${batch.totalInBatch} 张',
                    style: ThemeTypography.monoMetaStyle(
                      color: theme.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '中途退出可随时回来继续，仅处理本次新导入照片。',
                style: ThemeTypography.editorialCaptionStyle(
                  color: theme.textSecondary,
                  fontSize: 12.2,
                ),
              ),
              if (batch.totalSelectedCount > 0) ...<Widget>[
                const SizedBox(height: 10),
                Container(
                  key: const Key('v124_triage_selection_banner'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: theme.surfaceSecondary,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: theme.cardBorderColor),
                  ),
                  child: Text(
                    batch.hiddenSelectedCount > 0
                        ? '已选中 ${batch.totalSelectedCount} 张（其中 ${batch.hiddenSelectedCount} 张在当前筛选下已隐藏，执行前将重新核对范围）'
                        : '当前已选中 ${batch.totalSelectedCount} 张照片',
                    style: ThemeTypography.editorialCaptionStyle(
                      color: batch.hiddenSelectedCount > 0
                          ? theme.amberInk
                          : theme.textPrimary,
                      fontSize: 12.5,
                    ),
                  ),
                ),
              ],
              if (batch.canUndoLastMark &&
                  widget.onUndoMarkDone != null) ...<Widget>[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: _buildPillButton(
                    buttonKey: const Key('v124_triage_undo_btn'),
                    theme: theme,
                    label: '撤销上次整理标记',
                    primary: false,
                    enabled: true,
                    onTap: widget.onUndoMarkDone,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              for (var i = 0; i < batch.dateGroups.length; i++) ...<Widget>[
                if (i > 0) Divider(height: 16, color: theme.dividerColor),
                _buildDateGroupRow(theme, batch.dateGroups[i]),
              ],
            ],
          ),
        ),
        if (batch.assignPreview != null) ...<Widget>[
          const SizedBox(height: 12),
          _buildAssignImpactCard(theme, batch.assignPreview!),
        ],
      ],
    );
  }

  Widget _buildDateGroupRow(
    AdaptivePhotoTheme theme,
    V124TriageDateGroup group,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: <Widget>[
            Text(
              group.dateTitle,
              style: ThemeTypography.numeralStyle(
                color: theme.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              '可见 ${group.visibleCount} 张 · 已选 ${group.selectedCount} 张',
              style: ThemeTypography.monoMetaStyle(
                color: theme.textSecondary,
                fontSize: 12,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            _buildPillButton(
              buttonKey: ValueKey<String>(
                'v124_triage_select_day_${group.dateKey}',
              ),
              theme: theme,
              label: group.isAllVisibleSelected ? '取消当天全选' : '全选当天',
              primary: false,
              enabled:
                  group.visibleCount > 0 &&
                  widget.onToggleDateSelectAll != null,
              onTap: widget.onToggleDateSelectAll != null
                  ? () => widget.onToggleDateSelectAll!(group.dateKey)
                  : null,
            ),
            _buildPillButton(
              buttonKey: ValueKey<String>(
                'v124_triage_mark_done_${group.dateKey}',
              ),
              theme: theme,
              label: group.isCompleted ? '已标记完成' : '标记当天完成',
              primary: !group.isCompleted,
              enabled: !group.isCompleted && widget.onMarkDateDone != null,
              onTap: widget.onMarkDateDone != null
                  ? () => widget.onMarkDateDone!(group.dateKey)
                  : null,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildAssignImpactCard(
    AdaptivePhotoTheme theme,
    V124AlbumAssignImpactPreview preview,
  ) {
    final bool blockedByUnknownScope =
        preview.isSharedAlbum && !preview.canVerifySharingScope;
    return OpticalSurfaceCard(
      key: const Key('v124_triage_assign_impact_card'),
      theme: theme,
      borderColor: preview.isSharedAlbum
          ? theme.amberInk.withValues(alpha: 0.45)
          : theme.cardBorderColor,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '归入「${preview.targetAlbumTitle}」影响预览',
            style: ThemeTypography.sectionHeadingStyle(
              color: theme.textPrimary,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            blockedByUnknownScope
                ? '当前无法可靠判断共享范围，为保护隐私，本次仅允许本地相册整理。'
                : preview.isSharedAlbum
                ? '这是一个共享相册：确认后将有 ${preview.newlySharedPhotoCount} 张照片新增对「${preview.newVisiblePartnerLabel ?? '伴侣'}」可见。'
                : '这是本机私人相册：本次归册 ${preview.selectedPhotoCount} 张，不会改变共享范围。',
            style: ThemeTypography.bodyStyle(
              color: blockedByUnknownScope
                  ? theme.dangerColor
                  : theme.textSecondary,
              fontSize: 13.2,
            ),
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: _buildPillButton(
              buttonKey: const Key('v124_triage_confirm_assign_btn'),
              theme: theme,
              label: blockedByUnknownScope ? '仅支持本地整理' : '确认归入相册',
              primary: !blockedByUnknownScope,
              enabled:
                  !blockedByUnknownScope && widget.onConfirmAssignAlbum != null,
              onTap: widget.onConfirmAssignAlbum,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPillButton({
    required Key buttonKey,
    required AdaptivePhotoTheme theme,
    required String label,
    required bool primary,
    required bool enabled,
    required VoidCallback? onTap,
  }) {
    final bool canTap = enabled && onTap != null;
    return Semantics(
      button: true,
      enabled: canTap,
      excludeSemantics: true,
      label: label,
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
              color: !canTap
                  ? theme.surfaceSecondary
                  : primary
                  ? theme.controlActiveBg
                  : theme.cardSurfaceBg,
              borderRadius: BorderRadius.circular(theme.controlPillRadius),
              border: Border.all(
                color: !canTap
                    ? theme.cardBorderColor
                    : primary
                    ? theme.controlActiveBg
                    : theme.cardBorderColor,
              ),
            ),
            child: Text(
              label,
              style: ThemeTypography.bodyStyle(
                color: !canTap
                    ? theme.textSecondary
                    : primary
                    ? theme.controlActiveFg
                    : theme.textPrimary,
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
