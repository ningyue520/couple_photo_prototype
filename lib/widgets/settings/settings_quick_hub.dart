import 'package:material_ui/material_ui.dart';

import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../optical_surface_card.dart';
import '../spring_pressable.dart';

/// 画廊设置中心顶部单排金刚快捷方块（最近删除 / 隐私暗室 / 桌面小组件 / 电子时钟或离线换机）。
///
/// 采用单排紧凑卡片，兼顾极窄屏 `320dp @1.5x` 首屏空间与 `>= 48dp` 热区，同时严格维持各既有 Key 在面板中的唯一性。
class SettingsQuickHubGrid extends StatelessWidget {
  const SettingsQuickHubGrid({
    super.key,
    required this.theme,
    required this.trashCount,
    required this.vaultSubtitle,
    required this.busy,
    required this.onOpenTrashBin,
    required this.onOpenVault,
    required this.onOpenWidgetStudio,
    this.onOpenClockAlbum,
    this.onQuickBackup,
  });

  final AdaptivePhotoTheme theme;
  final int trashCount;
  final String vaultSubtitle;
  final bool busy;
  final VoidCallback onOpenTrashBin;
  final VoidCallback onOpenVault;
  final VoidCallback onOpenWidgetStudio;
  final VoidCallback? onOpenClockAlbum;
  final VoidCallback? onQuickBackup;

  @override
  Widget build(BuildContext context) {
    final List<Widget> tiles = <Widget>[
      _SettingsQuickTile(
        tileKey: const Key('settings_trash_tile'),
        icon: Icons.auto_delete_outlined,
        title: '最近删除',
        semanticSubtitle:
            trashCount > 0 ? '最近删除（30 天回收站），暂存 $trashCount 张' : '最近删除（30 天回收站）',
        badge: trashCount > 0 ? '$trashCount' : null,
        theme: theme,
        disabled: busy,
        onTap: onOpenTrashBin,
      ),
      _SettingsQuickTile(
        tileKey: const Key('settings_vault_tile'),
        icon: Icons.lock_outline_rounded,
        title: '隐私暗室',
        semanticSubtitle: vaultSubtitle,
        theme: theme,
        disabled: busy,
        onTap: onOpenVault,
      ),
      _SettingsQuickTile(
        tileKey: const Key('settings_widget_studio_tile'),
        icon: Icons.widgets_outlined,
        title: '桌面小组件',
        semanticSubtitle: '桌面杂志小组件，皮肤预览与一键添桌',
        theme: theme,
        disabled: busy,
        onTap: onOpenWidgetStudio,
      ),
      if (onOpenClockAlbum != null)
        _SettingsQuickTile(
          tileKey: const Key('settings_clock_album_tile'),
          icon: Icons.schedule_rounded,
          title: '电子时钟',
          semanticSubtitle: '全屏桌面电子时钟，表盘慢淡轮播',
          theme: theme,
          disabled: busy,
          onTap: onOpenClockAlbum!,
        )
      else if (onQuickBackup != null)
        _SettingsQuickTile(
          tileKey: const Key('settings_quick_backup_tile'),
          icon: Icons.archive_outlined,
          title: '离线换机',
          semanticSubtitle: '导出整库加密备份包或从备份还原',
          theme: theme,
          disabled: busy,
          onTap: onQuickBackup!,
        ),
    ];

    return IntrinsicHeight(
      key: const Key('settings_quick_hub_grid'),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (int i = 0; i < tiles.length; i++) ...<Widget>[
            if (i > 0) const SizedBox(width: 6),
            Expanded(child: tiles[i]),
          ],
        ],
      ),
    );
  }
}

class _SettingsQuickTile extends StatelessWidget {
  const _SettingsQuickTile({
    required this.tileKey,
    required this.icon,
    required this.title,
    required this.semanticSubtitle,
    this.badge,
    required this.theme,
    required this.disabled,
    required this.onTap,
  });

  final Key tileKey;
  final IconData icon;
  final String title;
  final String semanticSubtitle;
  final String? badge;
  final AdaptivePhotoTheme theme;
  final bool disabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '$title，$semanticSubtitle',
      child: Opacity(
        opacity: disabled ? 0.52 : 1.0,
        child: SpringPressable(
          key: tileKey,
          onTap: disabled ? null : onTap,
          borderRadius: 14,
          pressedScale: 0.98,
          rippleColor: theme.accent,
          child: OpticalSurfaceCard(
            theme: theme,
            borderRadius: 14,
            compact: true,
            suppressShadow: true,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: <Widget>[
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: theme.accent.withValues(
                            alpha: theme.isLight ? 0.12 : 0.22,
                          ),
                        ),
                        child: Icon(icon, size: 15.5, color: theme.accent),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: ThemeTypography.metaStyle(
                          color: theme.textPrimary,
                          fontSize: 11.4,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  if (badge != null && badge!.trim().isNotEmpty)
                    Positioned(
                      right: 0,
                      top: -2,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.accent,
                        ),
                        child: Text(
                          badge!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.monoMetaStyle(
                            color: theme.onAccent,
                            fontSize: 9.5,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 画廊设置分组快速定位锚点条（外观手感 / 备份换机 / 隐私安全 / 存储空间）。
class SettingsAnchorBar extends StatelessWidget {
  const SettingsAnchorBar({
    super.key,
    required this.theme,
    required this.activeAnchorId,
    required this.onSelectAnchor,
  });

  final AdaptivePhotoTheme theme;
  final String activeAnchorId;
  final void Function(String anchorId) onSelectAnchor;

  static const List<({String id, Key key, String label})> _items =
      <({String id, Key key, String label})>[
        (
          id: 'experience',
          key: Key('settings_anchor_experience'),
          label: '外观手感',
        ),
        (
          id: 'backup',
          key: Key('settings_anchor_backup'),
          label: '备份换机',
        ),
        (
          id: 'privacy',
          key: Key('settings_anchor_privacy'),
          label: '隐私安全',
        ),
        (
          id: 'storage',
          key: Key('settings_anchor_storage'),
          label: '存储空间',
        ),
      ];

  @override
  Widget build(BuildContext context) {
    final bool compact = MediaQuery.sizeOf(context).width <= 350;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Row(
        key: const Key('settings_anchor_bar'),
        children: <Widget>[
          for (int i = 0; i < _items.length; i++) ...<Widget>[
            if (i > 0) SizedBox(width: compact ? 4 : 6),
            Expanded(
              child: _SettingsAnchorChip(
                chipKey: _items[i].key,
                label: _items[i].label,
                selected: activeAnchorId == _items[i].id,
                compact: compact,
                theme: theme,
                onTap: () => onSelectAnchor(_items[i].id),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _SettingsAnchorChip extends StatelessWidget {
  const _SettingsAnchorChip({
    required this.chipKey,
    required this.label,
    required this.selected,
    required this.compact,
    required this.theme,
    required this.onTap,
  });

  final Key chipKey;
  final String label;
  final bool selected;
  final bool compact;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: '跳转到$label设置',
      child: SpringPressable(
        key: chipKey,
        onTap: onTap,
        borderRadius: 999,
        pressedScale: 0.97,
        rippleColor: theme.accent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          child: Center(
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 4 : 8,
                vertical: 5,
              ),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: selected
                    ? theme.accent.withValues(alpha: theme.isLight ? 0.14 : 0.24)
                    : theme.surfaceSecondary,
                border: Border.all(
                  color: selected
                      ? theme.accent.withValues(alpha: 0.45)
                      : theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: selected ? theme.accent : theme.textPrimary,
                  fontSize: compact ? 10.6 : 11.4,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
