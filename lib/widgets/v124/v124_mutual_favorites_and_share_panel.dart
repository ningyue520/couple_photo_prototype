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
