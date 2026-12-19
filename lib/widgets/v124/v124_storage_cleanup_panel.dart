import 'package:material_ui/material_ui.dart';

import '../../services/media_import_service.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../optical_surface_card.dart';
import '../spring_pressable.dart';

/// H3 空间分类安全清理面板整体状态。
enum V124StorageAuditState {
  loading,
  ready,
  unknownStats,
  loadFailed,
  cleaning,
  cleanedResult,
}

/// 单个空间分类条目（空字节传 `null`，绝不渲染为 0 B）。
@immutable
class V124StorageCategoryItem {
  const V124StorageCategoryItem({
    required this.id,
    required this.title,
    required this.description,
    required this.isCleanableGroup,
    required this.canClean,
    this.knownBytes,
    this.selected = false,
    this.unavailableReason,
  });

  final String id;
  final String title;
  final String description;
  final bool isCleanableGroup;
  final bool canClean;
  final int? knownBytes;
  final bool selected;
  final String? unavailableReason;

  String get formattedSize {
    final bytes = knownBytes;
    if (bytes == null || bytes < 0) {
      return '暂时无法统计';
    }
    return formatV124StorageBytes(bytes);
  }
}

/// 清理执行后的真实结果汇总（明确区分预计估算与实际释放，列示跳过与失败）。
@immutable
class V124StorageCleanupOutcome {
  const V124StorageCleanupOutcome({
    required this.actualReclaimedBytes,
    required this.cleanedFileCount,
    required this.skippedCount,
    required this.failedCount,
    this.skipReasons = const <String>[],
  });

  final int actualReclaimedBytes;
  final int cleanedFileCount;
  final int skippedCount;
  final int failedCount;
  final List<String> skipReasons;
}

/// H3 完整视图数据模型。
@immutable
class V124StorageCleanupViewData {
  const V124StorageCleanupViewData({
    required this.state,
    this.estimatedCleanableBytes,
    this.cleanableItems = const <V124StorageCategoryItem>[],
    this.protectedItems = const <V124StorageCategoryItem>[],
    this.trashKnownBytes,
    this.lowSpaceWarning = false,
    this.errorMessage,
    this.outcome,
  });

  final V124StorageAuditState state;
  final int? estimatedCleanableBytes;
  final List<V124StorageCategoryItem> cleanableItems;
  final List<V124StorageCategoryItem> protectedItems;
  final int? trashKnownBytes;
  final bool lowSpaceWarning;
  final String? errorMessage;
  final V124StorageCleanupOutcome? outcome;

  /// 将真实 [StorageHealthReport] 的 4 个可空分类字段映射为只读分类视图。
  /// 严格遵循 H3 契约：null 显示「暂时无法统计」，0 显示「0 B」；
  /// 在服务未授予并发锁联合清理权限前，所有新分类均禁用清理且不虚报可释放量。
  factory V124StorageCleanupViewData.fromStorageHealthReport(
    StorageHealthReport report,
  ) {
    final bool allUnknown =
        report.categoryProtectedMediaBytes == null &&
        report.categoryThumbnailBytes == null &&
        report.categorySharedMediaBytes == null &&
        report.categorySyncStagingBytes == null;
    return V124StorageCleanupViewData(
      state: allUnknown
          ? V124StorageAuditState.unknownStats
          : V124StorageAuditState.ready,
      estimatedCleanableBytes: null,
      lowSpaceWarning: report.lowSpace,
      trashKnownBytes: null,
      cleanableItems: <V124StorageCategoryItem>[
        V124StorageCategoryItem(
          id: 'cat_thumb',
          title: '缩略图缓存目录（仅统计）',
          description: '包含缩略图缓存与金字塔目录，已按实际路径去重',
          isCleanableGroup: true,
          canClean: false,
          knownBytes: report.categoryThumbnailBytes,
          unavailableReason: '当前版本未授予并发读保护下的分类清理权限，仅提供只读统计',
        ),
        V124StorageCategoryItem(
          id: 'cat_staging',
          title: '同步暂存目录（仅统计）',
          description: '包含活动与历史同步暂存，未区分活动传输占用前不开放清理',
          isCleanableGroup: true,
          canClean: false,
          knownBytes: report.categorySyncStagingBytes,
          unavailableReason: '当前版本未授予活动传输锁保护下的暂存清理权限，仅提供只读统计',
        ),
      ],
      protectedItems: <V124StorageCategoryItem>[
        V124StorageCategoryItem(
          id: 'cat_protected_media',
          title: '本地原件与留声（受保护）',
          description: '包含本地照片、配乐与留声目录（不含隐私暗室）',
          isCleanableGroup: false,
          canClean: false,
          knownBytes: report.categoryProtectedMediaBytes,
        ),
        V124StorageCategoryItem(
          id: 'cat_shared_media',
          title: '已下载的共享媒体（受保护）',
          description: '双人同步落盘目录，不代表可从对方安全重下',
          isCleanableGroup: false,
          canClean: false,
          knownBytes: report.categorySharedMediaBytes,
        ),
      ],
    );
  }
}

String formatV124StorageBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(0)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// A3 存储分类与安全清理纯视图组件（按可清和受保护分组，无有效统计时禁用清理）。
class V124StorageCleanupPanel extends StatelessWidget {
  const V124StorageCleanupPanel({
    super.key,
    required this.theme,
    required this.data,
    this.onToggleCategory,
    this.onStartClean,
    this.onRetryAudit,
    this.onClose,
  });

  final AdaptivePhotoTheme theme;
  final V124StorageCleanupViewData data;
  final ValueChanged<String>? onToggleCategory;
  final VoidCallback? onStartClean;
  final VoidCallback? onRetryAudit;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final selectedCleanable = data.cleanableItems.where(
      (item) =>
          item.canClean &&
          item.selected &&
          item.knownBytes != null &&
          item.knownBytes! > 0,
    );
    final bool hasValidSelectedEstimate =
        data.state == V124StorageAuditState.ready &&
        selectedCleanable.isNotEmpty &&
        data.estimatedCleanableBytes != null &&
        data.estimatedCleanableBytes! > 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (data.lowSpaceWarning) ...<Widget>[
          OpticalSurfaceCard(
            key: const Key('v124_storage_low_space_banner'),
            theme: theme,
            borderColor: theme.amberInk.withValues(alpha: 0.45),
            padding: const EdgeInsets.all(12),
            child: Text(
              '手机可用空间紧张，建议先清理可安全重建的缓存，再继续同步或导出。',
              style: ThemeTypography.bodyStyle(
                color: theme.textPrimary,
                fontSize: 13.5,
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
        _buildTopStatusCard(
          context,
          reduceMotion: reduceMotion,
          hasValidSelectedEstimate: hasValidSelectedEstimate,
        ),
        if (data.state == V124StorageAuditState.cleanedResult &&
            data.outcome != null) ...<Widget>[
          const SizedBox(height: 12),
          _buildOutcomeCard(data.outcome!),
        ],
        if (data.state != V124StorageAuditState.loading &&
            data.state != V124StorageAuditState.loadFailed) ...<Widget>[
          const SizedBox(height: 12),
          _buildGroupSection(
            sectionKey: const Key('v124_storage_cleanable_section'),
            title: data.cleanableItems.any((item) => item.canClean)
                ? '可安全清理'
                : '缓存与暂存占用',
            subtitle: data.cleanableItems.any((item) => item.canClean)
                ? '仅包含确定可重建的缩略图与无任务引用的失效临时片段'
                : '仅供查看，统计容量不代表可释放空间。',
            items: data.cleanableItems,
            selectable: data.state == V124StorageAuditState.ready,
          ),
          const SizedBox(height: 12),
          _buildGroupSection(
            sectionKey: const Key('v124_storage_protected_section'),
            title: '受保护范围（不参与清理）',
            subtitle: '原件、留声、已下载共享原图、固定保留、活动传输、暗室及未知归属均受保护',
            items: data.protectedItems,
            selectable: false,
          ),
          const SizedBox(height: 12),
          _buildTrashCard(),
        ],
      ],
    );
  }

  Widget _buildTopStatusCard(
    BuildContext context, {
    required bool reduceMotion,
    required bool hasValidSelectedEstimate,
  }) {
    final String headline = switch (data.state) {
      V124StorageAuditState.loading => '正在扫描存储分类…',
      V124StorageAuditState.loadFailed => '暂时无法统计空间占用',
      V124StorageAuditState.unknownStats => '暂时无法统计可清理空间',
      V124StorageAuditState.cleaning => '正在安全清理缓存…',
      V124StorageAuditState.cleanedResult =>
        '实际释放 ${formatV124StorageBytes(data.outcome?.actualReclaimedBytes ?? 0)}',
      V124StorageAuditState.ready =>
        data.estimatedCleanableBytes != null && data.estimatedCleanableBytes! > 0
            ? '预计可清理 ${formatV124StorageBytes(data.estimatedCleanableBytes!)}'
            : data.estimatedCleanableBytes == null
            ? '存储分类统计'
            : '当前无可清理缓存',
    };

    final String note = switch (data.state) {
      V124StorageAuditState.loading => '按实际文件去重统计，内存解码缓存不计入磁盘释放量。',
      V124StorageAuditState.loadFailed =>
        data.errorMessage ?? '统计过程受阻，你可以返回或稍后重试，现有照片不会受影响。',
      V124StorageAuditState.unknownStats =>
        '部分目录暂时不可读或引用未就绪，已禁用清理以保护你的照片。',
      V124StorageAuditState.cleaning => '清理前会再次复核下载、导出、迁移与读取占用，状态变化自动跳过。',
      V124StorageAuditState.cleanedResult => '以下为本次实际清理结果；移入回收站不计入已释放空间。',
      V124StorageAuditState.ready => data.estimatedCleanableBytes == null
          ? '以下分类仅供查看，未估算可清理空间。'
          : '清理前将再次复核文件占用，最终以实际释放量为准。',
    };

    return OpticalSurfaceCard(
      key: const Key('v124_storage_summary_card'),
      theme: theme,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          AnimatedSwitcher(
            duration: reduceMotion ? Duration.zero : AppMotion.quickSwitch,
            child: Align(
              key: ValueKey<String>(headline),
              alignment: Alignment.centerLeft,
              child: Text(
                headline,
                style: ThemeTypography.titleStyle(
                  color: theme.textPrimary,
                  fontSize: 20,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            note,
            style: ThemeTypography.bodyStyle(
              color: theme.textSecondary,
              fontSize: 13.5,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              if (data.state == V124StorageAuditState.loadFailed ||
                  data.state == V124StorageAuditState.unknownStats)
                _buildButton(
                  buttonKey: const Key('v124_storage_retry_btn'),
                  label: '重试统计',
                  primary: true,
                  enabled: onRetryAudit != null,
                  onTap: onRetryAudit,
                ),
              if (data.state != V124StorageAuditState.loadFailed)
                _buildButton(
                  buttonKey: const Key('v124_storage_clean_btn'),
                  label: data.state == V124StorageAuditState.cleaning
                      ? '清理中…'
                      : '清理所选缓存',
                  primary: hasValidSelectedEstimate,
                  enabled: hasValidSelectedEstimate && onStartClean != null,
                  onTap: onStartClean,
                ),
              if (onClose != null)
                _buildButton(
                  buttonKey: const Key('v124_storage_close_btn'),
                  label: '返回',
                  primary: false,
                  enabled: data.state != V124StorageAuditState.cleaning,
                  onTap: onClose,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildOutcomeCard(V124StorageCleanupOutcome outcome) {
    return OpticalSurfaceCard(
      key: const Key('v124_storage_outcome_card'),
      theme: theme,
      borderColor: theme.successColor.withValues(alpha: 0.45),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '清理结果明细',
            style: ThemeTypography.sectionHeadingStyle(
              color: theme.textPrimary,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '实际释放 ${formatV124StorageBytes(outcome.actualReclaimedBytes)} · '
            '已清理 ${outcome.cleanedFileCount} 项 · '
            '跳过 ${outcome.skippedCount} 项 · '
            '失败 ${outcome.failedCount} 项',
            style: ThemeTypography.numeralStyle(
              color: theme.textPrimary,
              fontSize: 13.5,
            ),
          ),
          if (outcome.skipReasons.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            for (final reason in outcome.skipReasons)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '• 已跳过：$reason',
                  style: ThemeTypography.editorialCaptionStyle(
                    color: theme.amberInk,
                    fontSize: 12.2,
                  ),
                ),
              ),
          ],
          if (outcome.failedCount > 0 && onRetryAudit != null) ...<Widget>[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: _buildButton(
                buttonKey: const Key('v124_storage_outcome_retry_btn'),
                label: '重新扫描并重试',
                primary: false,
                enabled: true,
                onTap: onRetryAudit,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildGroupSection({
    required Key sectionKey,
    required String title,
    required String subtitle,
    required List<V124StorageCategoryItem> items,
    required bool selectable,
  }) {
    return OpticalSurfaceCard(
      key: sectionKey,
      theme: theme,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            title,
            style: ThemeTypography.sectionHeadingStyle(
              color: theme.textPrimary,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.textSecondary,
              fontSize: 12.2,
            ),
          ),
          const SizedBox(height: 10),
          if (items.isEmpty)
            Text(
              '暂无该类记录',
              style: ThemeTypography.bodyStyle(
                color: theme.textSecondary,
                fontSize: 13,
              ),
            )
          else
            for (var i = 0; i < items.length; i++) ...<Widget>[
              if (i > 0) Divider(height: 14, color: theme.dividerColor),
              _buildCategoryRow(items[i], selectable: selectable),
            ],
        ],
      ),
    );
  }

  Widget _buildCategoryRow(
    V124StorageCategoryItem item, {
    required bool selectable,
  }) {
    final bool canToggle =
        selectable &&
        item.canClean &&
        item.knownBytes != null &&
        onToggleCategory != null;

    final rowContent = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (item.isCleanableGroup) ...<Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 2, right: 10),
            child: Icon(
              item.canClean
                  ? (item.selected
                        ? Icons.check_box_rounded
                        : Icons.check_box_outline_blank_rounded)
                  : Icons.block_rounded,
              size: 20,
              color: item.canClean
                  ? (item.selected ? theme.accent : theme.textSecondary)
                  : theme.textSecondary,
            ),
          ),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 2,
                children: <Widget>[
                  Text(
                    item.title,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    item.formattedSize,
                    style: ThemeTypography.monoMetaStyle(
                      color: item.knownBytes == null
                          ? theme.amberInk
                          : theme.textPrimary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                item.description,
                style: ThemeTypography.editorialCaptionStyle(
                  color: theme.textSecondary,
                  fontSize: 12.2,
                ),
              ),
              if (!item.canClean &&
                  item.isCleanableGroup &&
                  item.unavailableReason != null &&
                  item.unavailableReason!.isNotEmpty) ...<Widget>[
                const SizedBox(height: 3),
                Text(
                  item.unavailableReason!,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: theme.amberInk,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );

    if (!item.isCleanableGroup) {
      return rowContent;
    }

    return Semantics(
      button: canToggle,
      checked: item.canClean ? item.selected : null,
      enabled: canToggle,
      excludeSemantics: true,
      label: '${item.title}，${item.formattedSize}',
      onTap: canToggle ? () => onToggleCategory?.call(item.id) : null,
      child: SpringPressable(
        key: ValueKey<String>('v124_storage_cat_${item.id}'),
        onTap: canToggle ? () => onToggleCategory?.call(item.id) : null,
        borderRadius: 10,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: AppTheme.minTapTarget),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: rowContent,
          ),
        ),
      ),
    );
  }

  Widget _buildTrashCard() {
    final String trashSize = data.trashKnownBytes == null
        ? '暂时无法统计'
        : formatV124StorageBytes(data.trashKnownBytes!);
    return OpticalSurfaceCard(
      key: const Key('v124_storage_trash_card'),
      theme: theme,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 8,
            runSpacing: 4,
            children: <Widget>[
              Text(
                '回收站（单独列示）',
                style: ThemeTypography.sectionHeadingStyle(
                  color: theme.textPrimary,
                  fontSize: 14.5,
                ),
              ),
              Text(
                trashSize,
                style: ThemeTypography.monoMetaStyle(
                  color: theme.textSecondary,
                  fontSize: 12,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '移入回收站不视为已释放空间，需在回收站内手动永久清空后才会释放。',
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.textSecondary,
              fontSize: 12.2,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildButton({
    required Key buttonKey,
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
