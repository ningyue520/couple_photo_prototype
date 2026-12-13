import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../services/haptics_service.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../widgets/optical_surface_card.dart';
import '../../widgets/spring_pressable.dart';

/// V12.0-M3（U-02）双人共管中心底部「安全操作折叠栏」：
/// - 正常已配对状态下默认折叠，保持页面清爽聚焦；
/// - 当检测到未验签远端解绑信号或残留绑定锁等需要立即处理的异常态时自动展开；
/// - 内部按需收纳「异常绑定锁清除」与「体面解除绑定」，零功能缺失。
class CoupleSafetyActionsAccordion extends StatefulWidget {
  const CoupleSafetyActionsAccordion({
    super.key,
    required this.theme,
    required this.children,
    this.forceExpanded = false,
    this.title = '安全操作与解绑',
    this.subtitle = '解除双人绑定或清理异常锁，本地回忆完整保留',
  });

  final AdaptivePhotoTheme theme;
  final List<Widget> children;
  final bool forceExpanded;
  final String title;
  final String subtitle;

  @override
  State<CoupleSafetyActionsAccordion> createState() =>
      _CoupleSafetyActionsAccordionState();
}

class _CoupleSafetyActionsAccordionState
    extends State<CoupleSafetyActionsAccordion> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.forceExpanded;
  }

  @override
  void didUpdateWidget(covariant CoupleSafetyActionsAccordion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.forceExpanded && !_expanded) {
      _expanded = true;
    }
  }

  void _toggle() {
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    setState(() {
      _expanded = !_expanded;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.children.isEmpty) {
      return const SizedBox.shrink();
    }
    final bool effectiveExpanded = _expanded || widget.forceExpanded;

    return OpticalSurfaceCard(
      key: const Key('couple_safety_actions_accordion'),
      theme: widget.theme,
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Semantics(
            button: true,
            toggled: effectiveExpanded,
            label: '${widget.title}，${effectiveExpanded ? '已展开' : '已收起'}，轻点切换',
            child: SpringPressable(
              key: const Key('couple_safety_actions_toggle'),
              onTap: _toggle,
              borderRadius: 20,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    children: <Widget>[
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: widget.forceExpanded
                              ? widget.theme.dangerColor.withValues(alpha: 0.14)
                              : widget.theme.surfaceSecondary,
                        ),
                        child: Icon(
                          widget.forceExpanded
                              ? Icons.shield_outlined
                              : Icons.tune_rounded,
                          size: 16.5,
                          color: widget.forceExpanded
                              ? widget.theme.dangerColor
                              : widget.theme.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(
                              widget.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.sectionHeadingStyle(
                                color: widget.theme.textPrimary,
                                fontSize: 14.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 1.5),
                            Text(
                              widget.subtitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.editorialCaptionStyle(
                                color: widget.theme.textSecondary,
                                fontSize: 11.6,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Icon(
                        effectiveExpanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        size: 20,
                        color: widget.theme.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (effectiveExpanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Divider(
                    height: 1,
                    thickness: 0.6,
                    color: widget.theme.dividerColor,
                  ),
                  const SizedBox(height: 12),
                  for (int i = 0; i < widget.children.length; i++) ...<Widget>[
                    widget.children[i],
                    if (i < widget.children.length - 1)
                      const SizedBox(height: 12),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}
