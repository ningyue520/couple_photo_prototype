import 'package:material_ui/material_ui.dart';

import '../services/smart_trip_cluster_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';

/// F-03 相册页顶部可划走「智能出游 / 聚会一键成册」轻建议卡：
/// - 支持左右轻滑划走，也支持右上角一键关闭；
/// - 未配对单机态不渲染「共享给 TA」；已配对态支持一键切换是否同步共享；
/// - 全部交互热区严格 >= 44×44dp，严守 320dp 与 1.4x 大字体零溢出。
class SmartAlbumSuggestionCard extends StatefulWidget {
  const SmartAlbumSuggestionCard({
    super.key,
    required this.suggestion,
    required this.theme,
    required this.isPaired,
    required this.dpr,
    required this.onCreateAlbum,
    required this.onDismiss,
    this.onPreview,
    this.multiple = false,
  });

  final SmartAlbumSuggestion suggestion;
  final AdaptivePhotoTheme theme;
  final bool isPaired;
  final double dpr;
  final void Function(SmartAlbumSuggestion suggestion, bool shareWithPartner)
  onCreateAlbum;
  final VoidCallback onDismiss;
  final ValueChanged<bool>? onPreview;
  final bool multiple;

  @override
  State<SmartAlbumSuggestionCard> createState() =>
      _SmartAlbumSuggestionCardState();
}

class _SmartAlbumSuggestionCardState extends State<SmartAlbumSuggestionCard> {
  bool _shareWithPartner = false;

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final suggestion = widget.suggestion;
    final thumbCacheWidth = (56 * widget.dpr).round().clamp(96, 180);

    return Dismissible(
      key: ValueKey<String>('smart_cluster_dismiss_${suggestion.clusterId}'),
      direction: widget.multiple
          ? DismissDirection.up
          : DismissDirection.horizontal,
      onDismissed: (_) => widget.onDismiss(),
      child: OpticalSurfaceCard(
        key: const Key('smart_album_suggestion_card'),
        theme: theme,
        borderRadius: 20,
        compact: true,
        color: theme.cardSurfaceBg,
        padding: const EdgeInsets.fromLTRB(12, 11, 10, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                GestureDetector(
                  onTap: () => widget.onPreview?.call(_shareWithPartner),
                  child: _buildCoverThumb(theme, suggestion, thumbCacheWidth),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Icon(
                            suggestion.isGathering
                                ? Icons.celebration_outlined
                                : Icons.auto_awesome_outlined,
                            size: 13,
                            color: theme.accent,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              widget.multiple ? '智能成册 · 上滑略过' : '智能成册 · 右滑略过',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.eyebrowStyle.copyWith(
                                fontSize: 10.5,
                                color: theme.accent,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${suggestion.title} · ${suggestion.photoCount} 张',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.bodyStyle(
                          color: theme.textPrimary,
                          fontSize: 13.8,
                          height: 1.28,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        suggestion.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: theme.textSecondary,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                Semantics(
                  button: true,
                  label: '忽略智能成册建议',
                  child: SpringPressable(
                    key: const Key('smart_album_suggestion_dismiss_btn'),
                    onTap: widget.onDismiss,
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: theme.surfaceSecondary,
                          ),
                          child: Icon(
                            Icons.close_rounded,
                            size: 16,
                            color: theme.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                if (widget.onPreview != null)
                  TextButton(
                    onPressed: () => widget.onPreview!(_shareWithPartner),
                    child: Text(
                      '预览选片',
                      style: TextStyle(color: theme.accent, fontSize: 13),
                    ),
                  ),
                if (widget.isPaired)
                  Semantics(
                    button: true,
                    toggled: _shareWithPartner,
                    label: '建册后共享给伴侣',
                    child: SpringPressable(
                      key: const Key('smart_album_suggestion_share_toggle'),
                      onTap: () {
                        setState(() {
                          _shareWithPartner = !_shareWithPartner;
                        });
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
                          child: AnimatedContainer(
                            duration: AppMotion.quickSwitch,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: _shareWithPartner
                                  ? theme.accent.withValues(alpha: 0.14)
                                  : theme.surfaceSecondary,
                              border: Border.all(
                                color: _shareWithPartner
                                    ? theme.accent.withValues(alpha: 0.45)
                                    : theme.cardBorderColor,
                                width: 0.6,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  _shareWithPartner
                                      ? Icons.check_box_rounded
                                      : Icons.check_box_outline_blank_rounded,
                                  size: 15,
                                  color: _shareWithPartner
                                      ? theme.accent
                                      : theme.textSecondary,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '共享给 TA',
                                  style: ThemeTypography.metaStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                    color: _shareWithPartner
                                        ? theme.accent
                                        : theme.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                Semantics(
                  button: true,
                  label: '一键建册：${suggestion.title}',
                  child: SpringPressable(
                    key: const Key('smart_album_suggestion_create_btn'),
                    onTap: () => widget.onCreateAlbum(
                      suggestion,
                      widget.isPaired && _shareWithPartner,
                    ),
                    borderRadius: 999,
                    rippleColor: theme.controlActiveFg,
                    feedbackStyle: SpringFeedbackStyle.ritual,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: 44,
                        minWidth: 104,
                      ),
                      child: Center(
                        widthFactor: 1.0,
                        heightFactor: 1.0,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.controlActiveBg,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.auto_stories_rounded,
                                size: 15,
                                color: theme.controlActiveFg,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '一键建册',
                                style: ThemeTypography.metaStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: theme.controlActiveFg,
                                ),
                              ),
                            ],
                          ),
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
    );
  }

  Widget _buildCoverThumb(
    AdaptivePhotoTheme theme,
    SmartAlbumSuggestion suggestion,
    int cacheWidth,
  ) {
    final photo = suggestion.coverPhoto;
    final provider = PhotoImageProviders.thumbnail(
      photo.assetPath,
      cacheWidth: cacheWidth,
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 54,
        height: 54,
        color: theme.surfaceSecondary,
        child: Image(
          image: provider,
          fit: BoxFit.cover,
          alignment: photo.smartAlignment,
          errorBuilder: (context, error, stackTrace) => Icon(
            Icons.photo_library_outlined,
            size: 22,
            color: theme.textSecondary,
          ),
        ),
      ),
    );
  }
}
