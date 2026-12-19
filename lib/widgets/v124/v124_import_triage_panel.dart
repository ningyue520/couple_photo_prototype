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

/// H4 导入报告结果模型（严格区分总失败数、可精确定位重试数与未知结果，绝不把未知结果计入已跳过）。
@immutable
class V124ImportReportViewData {
  const V124ImportReportViewData({
    required this.selectedCount,
    required this.importedCount,
    required this.skippedCount,
    required this.failedCount,
    this.taskId = '',
    this.retryableCount = 0,
    this.unknownOutcomeCount = 0,
    this.duplicatePendingCount = 0,
    this.cancelledCount = 0,
    this.pendingCount = 0,
    this.alreadyAssignedToAlbum = false,
    this.isRetrying = false,
    this.canRetryTask = true,
    this.retryUnavailableHint,
    this.failureItems = const <V124ImportFailureItem>[],
  });

  final String taskId;
  final int selectedCount;
  final int importedCount;
  final int skippedCount;
  final int failedCount;
  final int retryableCount;
  final int unknownOutcomeCount;
  final int duplicatePendingCount;
  final int cancelledCount;
  final int pendingCount;
  final bool alreadyAssignedToAlbum;
  final bool isRetrying;
  final bool canRetryTask;
  final String? retryUnavailableHint;
  final List<V124ImportFailureItem> failureItems;

  bool get isCountConserved =>
      importedCount +
          skippedCount +
          failedCount +
          unknownOutcomeCount +
          duplicatePendingCount +
          cancelledCount +
          pendingCount ==
      selectedCount;

  bool get hasSourceAuthExpired => failureItems.any((e) => e.requiresReselect);

  int get nonRetryableFailureCount =>
      failedCount > retryableCount ? failedCount - retryableCount : 0;

  bool get canSubmitRetry =>
      !isRetrying &&
      canRetryTask &&
      retryableCount > 0 &&
      retryableCount <= failedCount;

  String get summaryLine {
    final parts = <String>['已导入 $importedCount 张'];
    if (skippedCount > 0) {
      parts.add('跳过 $skippedCount 张');
    }
    if (failedCount > 0) {
      parts.add('失败 $failedCount 张');
    }
    if (unknownOutcomeCount > 0) {
      parts.add('结果未知 $unknownOutcomeCount 张');
    }
    return parts.join(' · ');
  }

  String get organizeCtaLabel => alreadyAssignedToAlbum ? '继续整理这次导入' : '整理这次导入';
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

/// H4 归入相册的精确提交载荷（绑定稳定照片 ID 集合、目标相册与共享对象）。
@immutable
class V124AlbumAssignCommitRequest {
  const V124AlbumAssignCommitRequest({
    required this.targetAlbumId,
    required this.targetAlbumTitle,
    required this.photoIds,
    required this.isSharedAlbum,
    this.partnerMemberId,
    this.partnerDisplayName,
    required this.newlySharedPhotoCount,
    required this.onlyVisibleMode,
    required this.excludedHiddenPhotoIds,
  });

  final String targetAlbumId;
  final String targetAlbumTitle;
  final List<String> photoIds;
  final bool isSharedAlbum;
  final String? partnerMemberId;
  final String? partnerDisplayName;
  final int newlySharedPhotoCount;
  final bool onlyVisibleMode;
  final List<String> excludedHiddenPhotoIds;
}

/// H4 归入共享相册前的影响预览（必须精确绑定目标照片集合、排除集合与授权状态）。
@immutable
class V124AlbumAssignImpactPreview {
  const V124AlbumAssignImpactPreview({
    required this.targetAlbumTitle,
    required this.selectedPhotoCount,
    required this.isSharedAlbum,
    this.targetAlbumId = '',
    this.includedPhotoIds = const <String>[],
    this.excludedHiddenPhotoIds = const <String>[],
    this.onlyVisibleMode = false,
    this.newVisiblePartnerId,
    this.newVisiblePartnerLabel,
    this.newlySharedPhotoCount = 0,
    this.canVerifySharingScope = true,
    this.authorizationValid = true,
  });

  final String targetAlbumId;
  final String targetAlbumTitle;
  final int selectedPhotoCount;
  final List<String> includedPhotoIds;
  final List<String> excludedHiddenPhotoIds;
  final bool onlyVisibleMode;
  final bool isSharedAlbum;
  final String? newVisiblePartnerId;
  final String? newVisiblePartnerLabel;
  final int newlySharedPhotoCount;
  final bool canVerifySharingScope;
  final bool authorizationValid;
}

/// H4 归册预览一致性校验结果。
@immutable
class V124AssignScopeValidation {
  const V124AssignScopeValidation({required this.isValid, this.mismatchReason});

  final bool isValid;
  final String? mismatchReason;
}

/// 严格校验当前批次选中集合与归册预览快照是否逐项一致。
V124AssignScopeValidation validateV124AssignPreview(
  V124TriageBatchViewData batch,
  V124AlbumAssignImpactPreview preview,
) {
  if (batch.status != V124TriageBatchStatus.active) {
    return const V124AssignScopeValidation(
      isValid: false,
      mismatchReason: '批次状态不可提交，请刷新后重试。',
    );
  }
  if (!preview.authorizationValid) {
    return const V124AssignScopeValidation(
      isValid: false,
      mismatchReason: '相册授权或共享权限已变化，旧预览已失效，请重新核对。',
    );
  }
  if (preview.isSharedAlbum && !preview.canVerifySharingScope) {
    return const V124AssignScopeValidation(
      isValid: false,
      mismatchReason: '当前无法可靠判断共享范围，为保护隐私，本次仅允许本地相册整理。',
    );
  }
  if (preview.isSharedAlbum &&
      ((preview.newVisiblePartnerLabel == null ||
              preview.newVisiblePartnerLabel!.trim().isEmpty) &&
          (preview.newVisiblePartnerId == null ||
              preview.newVisiblePartnerId!.trim().isEmpty))) {
    return const V124AssignScopeValidation(
      isValid: false,
      mismatchReason: '无法确定共享可见对象，旧预览已拦截。',
    );
  }
  if (preview.selectedPhotoCount <= 0) {
    return const V124AssignScopeValidation(
      isValid: false,
      mismatchReason: '当前没有可归入的照片。',
    );
  }
  if (preview.newlySharedPhotoCount < 0 ||
      preview.newlySharedPhotoCount > preview.selectedPhotoCount) {
    return const V124AssignScopeValidation(
      isValid: false,
      mismatchReason: '新增共享张数异常，请重新生成预览。',
    );
  }

  final hasExplicitBatchIds = batch.selectedPhotoIds.isNotEmpty;
  final hasExplicitPreviewIds = preview.includedPhotoIds.isNotEmpty;
  final includedSet = preview.includedPhotoIds.toSet();
  final excludedSet = preview.excludedHiddenPhotoIds.toSet();

  if (hasExplicitPreviewIds &&
      (includedSet.length != preview.includedPhotoIds.length ||
          includedSet.length != preview.selectedPhotoCount)) {
    return const V124AssignScopeValidation(
      isValid: false,
      mismatchReason: '预览照片集合与预览计数不一致，请重新生成预览。',
    );
  }

  if (preview.onlyVisibleMode) {
    final expectedVisibleCount =
        batch.totalSelectedCount - batch.hiddenSelectedCount;
    if (preview.selectedPhotoCount != expectedVisibleCount ||
        preview.excludedHiddenPhotoIds.length != batch.hiddenSelectedCount) {
      return const V124AssignScopeValidation(
        isValid: false,
        mismatchReason: '筛选条件或隐藏项数量已变化，请重新核对仅处理可见项的预览。',
      );
    }
    if (hasExplicitBatchIds) {
      if (!hasExplicitPreviewIds) {
        return const V124AssignScopeValidation(
          isValid: false,
          mismatchReason: '预览缺少具体照片 ID 绑定，已阻止提交。',
        );
      }
      final expectedVisible = batch.visibleSelectedPhotoIds;
      final expectedExcluded = batch.selectedPhotoIds.difference(
        expectedVisible,
      );
      if (includedSet.length != expectedVisible.length ||
          !includedSet.containsAll(expectedVisible) ||
          excludedSet.length != expectedExcluded.length ||
          !excludedSet.containsAll(expectedExcluded)) {
        return const V124AssignScopeValidation(
          isValid: false,
          mismatchReason: '当前选中或排除的照片集合已变更，请重新生成预览。',
        );
      }
    }
    return const V124AssignScopeValidation(isValid: true);
  }

  // 非「仅处理可见项」模式：必须覆盖全部选中项，存在未说明的隐藏差异时一律拦截
  if (batch.hiddenSelectedCount > 0 &&
      preview.selectedPhotoCount != batch.totalSelectedCount) {
    return V124AssignScopeValidation(
      isValid: false,
      mismatchReason:
          '当前已选 ${batch.totalSelectedCount} 张（含 ${batch.hiddenSelectedCount} 张筛选隐藏项），但预览仅涵盖 ${preview.selectedPhotoCount} 张；请先明确仅处理可见项或重新生成完整预览。',
    );
  }
  if (preview.selectedPhotoCount != batch.totalSelectedCount ||
      preview.excludedHiddenPhotoIds.isNotEmpty) {
    return const V124AssignScopeValidation(
      isValid: false,
      mismatchReason: '当前选中范围与预览不一致，请重新核对后再确认。',
    );
  }
  if (hasExplicitBatchIds) {
    if (!hasExplicitPreviewIds) {
      return const V124AssignScopeValidation(
        isValid: false,
        mismatchReason: '预览缺少具体照片 ID 绑定，已阻止提交。',
      );
    }
    if (includedSet.length != batch.selectedPhotoIds.length ||
        !includedSet.containsAll(batch.selectedPhotoIds)) {
      return const V124AssignScopeValidation(
        isValid: false,
        mismatchReason: '已选照片内容发生变化（含同数量换图），旧预览已失效，请重新核对。',
      );
    }
  }
  return const V124AssignScopeValidation(isValid: true);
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
    this.selectedPhotoIds = const <String>{},
    this.visibleSelectedPhotoIds = const <String>{},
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
  final Set<String> selectedPhotoIds;
  final Set<String> visibleSelectedPhotoIds;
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
    this.onRetryFailedTask,
    this.onRetryFailedTaskAsync,
    this.onReselectExpiredSources,
    this.onStartOrganize,
    this.onToggleDateSelectAll,
    this.onMarkDateDone,
    this.onUndoMarkDone,
    this.onConfirmAssignAlbum,
    this.onConfirmAssignAlbumRequest,
    this.onRefreshAssignPreview,
    this.onRetryLoadBatch,
    this.initiallyShowFailures = false,
  });

  final AdaptivePhotoTheme theme;
  final V124ImportReportViewData? importReport;
  final V124TriageBatchViewData? triageBatch;
  final VoidCallback? onRetryFailedOnly;
  final ValueChanged<String>? onRetryFailedTask;
  final Future<bool> Function(String taskId)? onRetryFailedTaskAsync;
  final VoidCallback? onReselectExpiredSources;
  final VoidCallback? onStartOrganize;
  final ValueChanged<String>? onToggleDateSelectAll;
  final ValueChanged<String>? onMarkDateDone;
  final VoidCallback? onUndoMarkDone;
  final VoidCallback? onConfirmAssignAlbum;
  final ValueChanged<V124AlbumAssignCommitRequest>? onConfirmAssignAlbumRequest;
  final VoidCallback? onRefreshAssignPreview;
  final VoidCallback? onRetryLoadBatch;
  final bool initiallyShowFailures;

  @override
  State<V124ImportTriagePanel> createState() => _V124ImportTriagePanelState();
}

enum _RetrySubmitPhase { idle, submitting, submitted }

class _V124ImportTriagePanelState extends State<V124ImportTriagePanel> {
  late bool _showFailures;
  _RetrySubmitPhase _retryPhase = _RetrySubmitPhase.idle;
  String? _retryBoundTaskId;
  int _retrySubmitEpoch = 0;

  @override
  void initState() {
    super.initState();
    _showFailures = widget.initiallyShowFailures;
  }

  @override
  void didUpdateWidget(covariant V124ImportTriagePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.importReport?.taskId != widget.importReport?.taskId ||
        (oldWidget.importReport?.isRetrying == true &&
            widget.importReport?.isRetrying == false)) {
      _retrySubmitEpoch++;
      _retryPhase = _RetrySubmitPhase.idle;
      _retryBoundTaskId = null;
    }
  }

  Future<void> _handleRetryTap(V124ImportReportViewData report) async {
    if (!report.canSubmitRetry) return;
    final bool sameBoundTask =
        _retryBoundTaskId != null && _retryBoundTaskId == report.taskId;
    if (sameBoundTask && _retryPhase != _RetrySubmitPhase.idle) {
      return;
    }
    final asyncCallback = widget.onRetryFailedTaskAsync;
    if (asyncCallback != null) {
      final int epoch = ++_retrySubmitEpoch;
      final String targetTaskId = report.taskId;
      setState(() {
        _retryBoundTaskId = targetTaskId;
        _retryPhase = _RetrySubmitPhase.submitting;
      });
      var accepted = false;
      try {
        accepted = await asyncCallback(targetTaskId);
      } catch (_) {
        accepted = false;
      }
      if (!mounted ||
          _retrySubmitEpoch != epoch ||
          widget.importReport?.taskId != targetTaskId) {
        return;
      }
      setState(() {
        if (accepted) {
          _retryBoundTaskId = targetTaskId;
          _retryPhase = _RetrySubmitPhase.submitted;
        } else {
          _retryBoundTaskId = null;
          _retryPhase = _RetrySubmitPhase.idle;
        }
      });
      return;
    }
    setState(() {
      _retryBoundTaskId = report.taskId;
      _retryPhase = _RetrySubmitPhase.submitted;
    });
    if (widget.onRetryFailedTask != null) {
      widget.onRetryFailedTask!(report.taskId);
    } else {
      widget.onRetryFailedOnly?.call();
    }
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
          if (report.failedCount > 0) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              report.canSubmitRetry
                  ? '失败 ${report.failedCount} 张中，有 ${report.retryableCount} 张可直接重试${report.nonRetryableFailureCount > 0 ? '，另有 ${report.nonRetryableFailureCount} 张无法自动定位或授权已失效需重新选择' : ''}。'
                  : (report.retryUnavailableHint ??
                        '失败 ${report.failedCount} 张中当前可自动重试 0 张（来源权限已失效、任务已过期或进程重启），请重新选择未导入照片。'),
              key: const Key('v124_import_retry_breakdown_text'),
              style: ThemeTypography.editorialCaptionStyle(
                color: report.canSubmitRetry
                    ? theme.textSecondary
                    : theme.amberInk,
                fontSize: 12.5,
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
                if (report.failureItems.isNotEmpty)
                  _buildPillButton(
                    buttonKey: const Key('v124_import_toggle_failures_btn'),
                    theme: theme,
                    label: _showFailures ? '收起失败原因' : '查看失败原因',
                    primary: false,
                    enabled: true,
                    onTap: () => setState(() => _showFailures = !_showFailures),
                  ),
                if (widget.onRetryFailedTaskAsync != null ||
                    widget.onRetryFailedTask != null ||
                    widget.onRetryFailedOnly != null)
                  _buildPillButton(
                    buttonKey: const Key('v124_import_retry_failed_btn'),
                    theme: theme,
                    label: report.isRetrying
                        ? '正在重试…'
                        : (_retryBoundTaskId == report.taskId &&
                              _retryPhase == _RetrySubmitPhase.submitting)
                        ? '正在提交…'
                        : (_retryBoundTaskId == report.taskId &&
                              _retryPhase == _RetrySubmitPhase.submitted)
                        ? '已提交重试'
                        : report.retryableCount > 0
                        ? '重试可定位的 ${report.retryableCount} 张'
                        : '无可自动重试项',
                    primary: report.importedCount == 0 && report.canSubmitRetry,
                    enabled:
                        report.canSubmitRetry &&
                        !(_retryBoundTaskId == report.taskId &&
                            _retryPhase != _RetrySubmitPhase.idle),
                    onTap: () => _handleRetryTap(report),
                  ),
                if ((report.hasSourceAuthExpired ||
                        report.nonRetryableFailureCount > 0 ||
                        !report.canSubmitRetry) &&
                    widget.onReselectExpiredSources != null)
                  _buildPillButton(
                    buttonKey: const Key('v124_import_reselect_btn'),
                    theme: theme,
                    label: '重新选择失效项',
                    primary: false,
                    enabled: !report.isRetrying,
                    onTap: widget.onReselectExpiredSources,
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '最近导入的照片已整理完成。旧相册历史照片不会自动变成积压任务。',
              style: ThemeTypography.bodyStyle(
                color: theme.textSecondary,
                fontSize: 13.5,
              ),
            ),
            if (batch.canUndoLastMark && widget.onUndoMarkDone != null)
              _buildPillButton(
                buttonKey: const Key('v124_triage_undo_btn'),
                theme: theme,
                label: '撤销上次整理标记',
                primary: false,
                enabled: true,
                onTap: widget.onUndoMarkDone,
              ),
          ],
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
          _buildAssignImpactCard(theme, batch, batch.assignPreview!),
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
    V124TriageBatchViewData batch,
    V124AlbumAssignImpactPreview preview,
  ) {
    final validation = validateV124AssignPreview(batch, preview);
    final bool blockedByUnknownScope =
        preview.isSharedAlbum && !preview.canVerifySharingScope;
    final bool canConfirm =
        validation.isValid &&
        (widget.onConfirmAssignAlbumRequest != null ||
            widget.onConfirmAssignAlbum != null);

    final String scopeSummary =
        preview.onlyVisibleMode && preview.excludedHiddenPhotoIds.isNotEmpty
        ? '本次仅处理当前可见的 ${preview.selectedPhotoCount} 张，已排除当前筛选隐藏的 ${preview.excludedHiddenPhotoIds.length} 张。'
        : '本次将处理已选中的全部 ${preview.selectedPhotoCount} 张照片。';

    final String impactDetail = !validation.isValid
        ? (validation.mismatchReason ?? '当前选中范围或权限已变化，请重新核对预览。')
        : preview.isSharedAlbum
        ? '$scopeSummary这是一个共享相册：其中 ${preview.newlySharedPhotoCount} 张将新增对「${preview.newVisiblePartnerLabel ?? '伴侣'}」可见${preview.newlySharedPhotoCount < preview.selectedPhotoCount ? '（其余 ${preview.selectedPhotoCount - preview.newlySharedPhotoCount} 张此前已可见）' : ''}。'
        : '$scopeSummary这是本机私人相册，不会改变共享范围。';

    return OpticalSurfaceCard(
      key: const Key('v124_triage_assign_impact_card'),
      theme: theme,
      borderColor: !validation.isValid
          ? theme.dangerColor.withValues(alpha: 0.45)
          : preview.isSharedAlbum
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
            impactDetail,
            key: const Key('v124_triage_assign_impact_text'),
            style: ThemeTypography.bodyStyle(
              color: !validation.isValid
                  ? theme.dangerColor
                  : theme.textSecondary,
              fontSize: 13.2,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              _buildPillButton(
                buttonKey: const Key('v124_triage_confirm_assign_btn'),
                theme: theme,
                label: blockedByUnknownScope
                    ? '仅支持本地整理'
                    : !validation.isValid
                    ? '范围已变更，需重新核对'
                    : '确认归入 ${preview.selectedPhotoCount} 张',
                primary: canConfirm,
                enabled: canConfirm,
                onTap: () {
                  final recheck = validateV124AssignPreview(batch, preview);
                  if (!recheck.isValid) return;
                  final request = V124AlbumAssignCommitRequest(
                    targetAlbumId: preview.targetAlbumId,
                    targetAlbumTitle: preview.targetAlbumTitle,
                    photoIds: List<String>.unmodifiable(
                      preview.includedPhotoIds,
                    ),
                    isSharedAlbum: preview.isSharedAlbum,
                    partnerMemberId: preview.newVisiblePartnerId,
                    partnerDisplayName: preview.newVisiblePartnerLabel,
                    newlySharedPhotoCount: preview.newlySharedPhotoCount,
                    onlyVisibleMode: preview.onlyVisibleMode,
                    excludedHiddenPhotoIds: List<String>.unmodifiable(
                      preview.excludedHiddenPhotoIds,
                    ),
                  );
                  if (widget.onConfirmAssignAlbumRequest != null) {
                    widget.onConfirmAssignAlbumRequest!(request);
                  } else {
                    widget.onConfirmAssignAlbum?.call();
                  }
                },
              ),
              if (!validation.isValid && widget.onRefreshAssignPreview != null)
                _buildPillButton(
                  buttonKey: const Key('v124_triage_refresh_preview_btn'),
                  theme: theme,
                  label: '重新生成预览',
                  primary: true,
                  enabled: true,
                  onTap: widget.onRefreshAssignPreview,
                ),
            ],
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
