import 'package:material_ui/material_ui.dart';

import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../optical_surface_card.dart';
import '../spring_pressable.dart';

/// H5 心动筛选模式（并入现有照片筛选，不新增一级导航）。
enum V124HeartFilterScope { myFavorites, mutualFavorites }

/// H5 共同精选数据可用状态。
enum V124MutualFavoritesStatus {
  loading,
  available,
  unpaired,
  empty,
  offlineStale,
  unsupportedFallback,
  loadFailed,
  revoked,
}

/// H5 筛选条与状态提示视图模型。
@immutable
class V124MutualFavoritesViewData {
  const V124MutualFavoritesViewData({
    required this.activeScope,
    required this.status,
    this.myFavoriteCount = 0,
    this.mutualFavoriteCount = 0,
    this.lastSyncedTimeLabel,
    this.canOpenPostcard = false,
  });

  final V124HeartFilterScope activeScope;
  final V124MutualFavoritesStatus status;
  final int myFavoriteCount;
  final int mutualFavoriteCount;
  final String? lastSyncedTimeLabel;
  final bool canOpenPostcard;
}

/// A6 「我喜欢的 / 我们都喜欢」筛选切换与全态反馈卡片。
class V124MutualFavoritesBanner extends StatelessWidget {
  const V124MutualFavoritesBanner({
    super.key,
    required this.theme,
    required this.data,
    this.onScopeChanged,
    this.onOpenPostcard,
    this.onRetryLoad,
  });

  final AdaptivePhotoTheme theme;
  final V124MutualFavoritesViewData data;
  final ValueChanged<V124HeartFilterScope>? onScopeChanged;
  final VoidCallback? onOpenPostcard;
  final VoidCallback? onRetryLoad;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final bool isMutual =
        data.activeScope == V124HeartFilterScope.mutualFavorites;

    return OpticalSurfaceCard(
      key: const Key('v124_mutual_favorites_card'),
      theme: theme,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              _buildScopeChip(
                chipKey: const Key('v124_filter_my_hearts_chip'),
                label: '我喜欢的（${data.myFavoriteCount}）',
                selected: !isMutual,
                reduceMotion: reduceMotion,
                onTap: onScopeChanged != null
                    ? () => onScopeChanged!(V124HeartFilterScope.myFavorites)
                    : null,
              ),
              _buildScopeChip(
                chipKey: const Key('v124_filter_mutual_hearts_chip'),
                label:
                    data.status == V124MutualFavoritesStatus.revoked ||
                        data.status == V124MutualFavoritesStatus.unpaired ||
                        data.status == V124MutualFavoritesStatus.loadFailed ||
                        data.status ==
                            V124MutualFavoritesStatus.unsupportedFallback
                    ? '我们都喜欢'
                    : '我们都喜欢（${data.mutualFavoriteCount}）',
                selected: isMutual,
                reduceMotion: reduceMotion,
                onTap: onScopeChanged != null
                    ? () =>
                          onScopeChanged!(V124HeartFilterScope.mutualFavorites)
                    : null,
              ),
            ],
          ),
          if (isMutual) ...<Widget>[
            const SizedBox(height: 12),
            _buildMutualStateBody(),
          ],
        ],
      ),
    );
  }

  Widget _buildMutualStateBody() {
    switch (data.status) {
      case V124MutualFavoritesStatus.loading:
        return Text(
          '正在核对双方共享范围内的心动记录…',
          style: ThemeTypography.bodyStyle(
            color: theme.textSecondary,
            fontSize: 13.5,
          ),
        );
      case V124MutualFavoritesStatus.unpaired:
        return Text(
          '当前未配对，仅展示你的个人心动。与伴侣配对并开启共享相册后，即可查看跨相册的「我们都喜欢」。',
          key: const Key('v124_mutual_unpaired_text'),
          style: ThemeTypography.bodyStyle(
            color: theme.textSecondary,
            fontSize: 13.5,
          ),
        );
      case V124MutualFavoritesStatus.empty:
        return Text(
          '在同一张照片上都点过心动，就会出现在这里',
          key: const Key('v124_mutual_empty_text'),
          style: ThemeTypography.bodyStyle(
            color: theme.textSecondary,
            fontSize: 13.8,
          ),
        );
      case V124MutualFavoritesStatus.unsupportedFallback:
        return Text(
          '当前版本数据暂无法可靠区分双方心动，已保留「我喜欢的」个人精选，不展示未核实的共同结果。',
          key: const Key('v124_mutual_unsupported_text'),
          style: ThemeTypography.bodyStyle(
            color: theme.amberInk,
            fontSize: 13.2,
          ),
        );
      case V124MutualFavoritesStatus.loadFailed:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              '共同心动数据读取失败，请重试。',
              key: const Key('v124_mutual_error_text'),
              style: ThemeTypography.bodyStyle(
                color: theme.dangerColor,
                fontSize: 13.5,
              ),
            ),
            if (onRetryLoad != null) ...<Widget>[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: _buildAction(
                  buttonKey: const Key('v124_mutual_retry_btn'),
                  label: '重试读取',
                  primary: true,
                  enabled: true,
                  onTap: onRetryLoad,
                ),
              ),
            ],
          ],
        );
      case V124MutualFavoritesStatus.revoked:
        return Text(
          '共享范围或配对状态已变更，已清除失效的共同精选记录。',
          key: const Key('v124_mutual_revoked_text'),
          style: ThemeTypography.bodyStyle(
            color: theme.textSecondary,
            fontSize: 13.5,
          ),
        );
      case V124MutualFavoritesStatus.offlineStale:
      case V124MutualFavoritesStatus.available:
        final bool offline =
            data.status == V124MutualFavoritesStatus.offlineStale;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              offline && data.mutualFavoriteCount == 0
                  ? '在同一张照片上都点过心动，就会出现在这里'
                  : '跨相册共选出 ${data.mutualFavoriteCount} 张双方心动的照片。',
              key: offline && data.mutualFavoriteCount == 0
                  ? const Key('v124_mutual_empty_text')
                  : null,
              style: ThemeTypography.bodyStyle(
                color: theme.textPrimary,
                fontSize: 13.8,
                fontWeight: FontWeight.w500,
              ),
            ),
            if (offline) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                data.lastSyncedTimeLabel != null &&
                        data.lastSyncedTimeLabel!.isNotEmpty
                    ? '当前离线 · 显示最近同步结果（${data.lastSyncedTimeLabel}）'
                    : '当前离线 · 显示本地记录，同步时间未知',
                key: const Key('v124_mutual_offline_time_text'),
                style: ThemeTypography.monoMetaStyle(
                  color: theme.amberInk,
                  fontSize: 12,
                ),
              ),
            ],
            if (!data.canOpenPostcard && data.mutualFavoriteCount > 0) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                '长按照片选择一张，即可制作明信片。',
                style: ThemeTypography.editorialCaptionStyle(
                  color: theme.textSecondary,
                  fontSize: 12,
                ),
              ),
            ],
            if (data.canOpenPostcard &&
                data.mutualFavoriteCount > 0 &&
                onOpenPostcard != null) ...<Widget>[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: _buildAction(
                  buttonKey: const Key('v124_mutual_open_postcard_btn'),
                  label: '进入明信片制作',
                  primary: true,
                  enabled: true,
                  onTap: onOpenPostcard,
                ),
              ),
            ],
          ],
        );
    }
  }

  Widget _buildScopeChip({
    required Key chipKey,
    required String label,
    required bool selected,
    required bool reduceMotion,
    required VoidCallback? onTap,
  }) {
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
          constraints: const BoxConstraints(
            minHeight: AppTheme.minTapTarget,
            minWidth: AppTheme.minTapTarget,
          ),
          child: AnimatedContainer(
            duration: reduceMotion ? Duration.zero : AppMotion.quickSwitch,
            curve: AppMotion.switchCurve,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: selected ? theme.controlActiveBg : theme.surfaceSecondary,
              border: Border.all(
                color: selected ? theme.accent : theme.cardBorderColor,
              ),
            ),
            child: Text(
              label,
              style: ThemeTypography.bodyStyle(
                color: selected ? theme.controlActiveFg : theme.textPrimary,
                fontSize: 13.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAction({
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
            decoration: BoxDecoration(
              color: primary ? theme.controlActiveBg : theme.cardSurfaceBg,
              borderRadius: BorderRadius.circular(theme.controlPillRadius),
              border: Border.all(
                color: primary ? theme.controlActiveBg : theme.cardBorderColor,
              ),
            ),
            child: Text(
              label,
              style: ThemeTypography.bodyStyle(
                color: primary ? theme.controlActiveFg : theme.textPrimary,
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

/// H6 分享预览类型（照片批量/单张 vs 明信片成品）。
enum V124SharePreviewKind { photoBatch, postcard }

/// H6 分享前格式与权限预检视图模型。
@immutable
class V124SharePreviewViewData {
  const V124SharePreviewViewData({
    required this.kind,
    required this.selectedCount,
    required this.supportedPrivateCopyCount,
    required this.unsupportedCount,
    this.motionCount = 0,
    this.removedMetadataLabels = const <String>[
      '拍摄位置（GPS）',
      '设备与相机参数',
      '注释与扩展元信息',
    ],
    this.unsupportedSummary,
    this.authorizationRevoked = false,
    this.isChecking = false,
  });

  final V124SharePreviewKind kind;
  final int selectedCount;
  final int supportedPrivateCopyCount;
  final int unsupportedCount;
  final int motionCount;
  final List<String> removedMetadataLabels;
  final String? unsupportedSummary;
  final bool authorizationRevoked;
  final bool isChecking;

  bool get canSendProtectedCopy =>
      !authorizationRevoked &&
      !isChecking &&
      selectedCount > 0 &&
      supportedPrivateCopyCount == selectedCount &&
      unsupportedCount == 0;

  bool get canSendOriginal =>
      !authorizationRevoked && !isChecking && selectedCount > 0;
}

/// A7 分享结果预览确认纯视图组件（严禁降级发原图，不记忆原图为默认）。
class V124SharePreviewPanel extends StatelessWidget {
  const V124SharePreviewPanel({
    super.key,
    required this.theme,
    required this.data,
    this.onConfirmProtectedCopy,
    this.onConfirmOriginal,
    this.onConfirmPostcardShare,
    this.onBackToReselect,
  });

  final AdaptivePhotoTheme theme;
  final V124SharePreviewViewData data;
  final VoidCallback? onConfirmProtectedCopy;
  final VoidCallback? onConfirmOriginal;
  final VoidCallback? onConfirmPostcardShare;
  final VoidCallback? onBackToReselect;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          data.kind == V124SharePreviewKind.postcard
              ? '明信片外发确认'
              : '分享结果预览（已选 ${data.selectedCount} 张）',
          style: ThemeTypography.sectionHeadingStyle(
            color: theme.textPrimary,
            fontSize: 16,
          ),
        ),
        const SizedBox(height: 8),
        if (data.authorizationRevoked) ...<Widget>[
          Text(
            '所选照片已撤销共享、设为隐藏或移入暗室，已停止本次发布。',
            key: const Key('v124_share_revoked_text'),
            style: ThemeTypography.bodyStyle(
              color: theme.dangerColor,
              fontSize: 13.8,
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: _buildBtn(
              buttonKey: const Key('v124_share_back_btn'),
              label: '返回',
              primary: false,
              enabled: onBackToReselect != null,
              onTap: onBackToReselect,
            ),
          ),
        ] else if (data.kind == V124SharePreviewKind.postcard) ...<Widget>[
          Text(
            '将分享当前预览的明信片静态成品画面，不会自动附加原照片备注。',
            style: ThemeTypography.bodyStyle(
              color: theme.textPrimary,
              fontSize: 13.8,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '提醒：已印在明信片画面内的文字与图案仍然可见；交出给系统分享面板后无法撤回。',
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.amberInk,
              fontSize: 12.5,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              _buildBtn(
                buttonKey: const Key('v124_share_postcard_confirm_btn'),
                label: '分享明信片成品',
                primary: true,
                enabled: !data.isChecking && onConfirmPostcardShare != null,
                onTap: onConfirmPostcardShare,
              ),
              _buildBtn(
                buttonKey: const Key('v124_share_back_btn'),
                label: '返回修改',
                primary: false,
                enabled: onBackToReselect != null,
                onTap: onBackToReselect,
              ),
            ],
          ),
        ] else ...<Widget>[
          _buildPhotoBatchDetails(),
        ],
      ],
    );
    return OpticalSurfaceCard(
      key: const Key('v124_share_preview_card'),
      theme: theme,
      padding: const EdgeInsets.all(16),
      child: reduceMotion
          ? body
          : AnimatedSize(
              duration: AppMotion.quickSwitch,
              curve: AppMotion.switchCurve,
              child: body,
            ),
    );
  }

  Widget _buildPhotoBatchDetails() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: theme.surfaceSecondary,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: theme.cardBorderColor),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '支持隐私副本：${data.supportedPrivateCopyCount} 张 · 不支持：${data.unsupportedCount} 张',
                key: const Key('v124_share_support_count_text'),
                style: ThemeTypography.numeralStyle(
                  color: theme.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '隐私副本将移除：${data.removedMetadataLabels.join('、')}。',
                style: ThemeTypography.editorialCaptionStyle(
                  color: theme.textSecondary,
                  fontSize: 12.5,
                ),
              ),
              if (data.motionCount > 0) ...<Widget>[
                const SizedBox(height: 4),
                Text(
                  '包含 ${data.motionCount} 张实况照片：隐私副本只分享静图，附加动态片段会被移除。',
                  key: const Key('v124_share_motion_still_only_text'),
                  style: ThemeTypography.editorialCaptionStyle(
                    color: theme.amberInk,
                    fontSize: 12.5,
                  ),
                ),
              ],
              const SizedBox(height: 4),
              Text(
                '注意：画面中的车牌、人脸和文字仍然可见；交出给系统分享后无法撤回。',
                style: ThemeTypography.editorialCaptionStyle(
                  color: theme.textSecondary,
                  fontSize: 12.5,
                ),
              ),
            ],
          ),
        ),
        if (data.unsupportedCount > 0) ...<Widget>[
          const SizedBox(height: 10),
          Container(
            key: const Key('v124_share_unsupported_warning'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.dangerColor.withValues(
                alpha: theme.isLight ? 0.10 : 0.18,
              ),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: theme.dangerColor.withValues(alpha: 0.4),
              ),
            ),
            child: Text(
              data.unsupportedSummary ??
                  '有 ${data.unsupportedCount} 张照片（如 HEIC、含 ICC 色彩配置或损坏文件）无法生成隐私副本，不会自动降级发送原图。请返回重选。',
              style: ThemeTypography.bodyStyle(
                color: theme.dangerColor,
                fontSize: 13,
              ),
            ),
          ),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            _buildBtn(
              buttonKey: const Key('v124_share_protected_btn'),
              label: '发送隐私副本（静图）',
              primary: true,
              enabled:
                  data.canSendProtectedCopy && onConfirmProtectedCopy != null,
              onTap: onConfirmProtectedCopy,
            ),
            _buildBtn(
              buttonKey: const Key('v124_share_back_btn'),
              label: '返回重选',
              primary: false,
              enabled: onBackToReselect != null,
              onTap: onBackToReselect,
            ),
          ],
        ),
        const SizedBox(height: 10),
        Divider(height: 1, color: theme.dividerColor),
        const SizedBox(height: 10),
        Text(
          '原图可能包含定位、设备信息或动态内容（不会设为默认选项）：',
          style: ThemeTypography.editorialCaptionStyle(
            color: theme.textSecondary,
            fontSize: 12.2,
          ),
        ),
        const SizedBox(height: 6),
        Align(
          alignment: Alignment.centerLeft,
          child: _buildBtn(
            buttonKey: const Key('v124_share_original_btn'),
            label: '本次单独分享原图',
            primary: false,
            enabled: data.canSendOriginal && onConfirmOriginal != null,
            onTap: onConfirmOriginal,
          ),
        ),
      ],
    );
  }

  Widget _buildBtn({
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
