part of '../couple_sync_center_page.dart';

class _SyncSubmitButton extends StatelessWidget {
  const _SyncSubmitButton({
    super.key,
    required this.theme,
    required this.label,
    required this.icon,
    required this.onTap,
    this.secondary = false,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  final bool secondary;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onTap != null;
    final Color bg = secondary
        ? theme.surfaceSecondary.withValues(alpha: enabled ? 0.78 : 0.42)
        : theme.controlActiveBg.withValues(alpha: enabled ? 1.0 : 0.55);
    final Color fg = secondary ? theme.textPrimary : theme.controlActiveFg;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 14,
        child: Container(
          constraints: const BoxConstraints(minHeight: 46),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(14),
            border: secondary
                ? Border.all(color: theme.cardBorderColor, width: 0.7)
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(icon, size: 16, color: fg),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: fg,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MyLanQrDialog extends StatefulWidget {
  const _MyLanQrDialog({
    required this.resolveShortCode,
    required this.theme,
    required this.onAttachRevisionNotifier,
    required this.onDetachRevisionNotifier,
    required this.resolveQrSnapshot,
    required this.onRefresh,
  });

  final String Function() resolveShortCode;

  final AdaptivePhotoTheme theme;
  final ValueChanged<ValueNotifier<int>> onAttachRevisionNotifier;
  final ValueChanged<ValueNotifier<int>> onDetachRevisionNotifier;
  final ({String qrData, bool isRefreshing, String statusText}) Function()
  resolveQrSnapshot;
  final Future<void> Function() onRefresh;

  @override
  State<_MyLanQrDialog> createState() => _MyLanQrDialogState();
}

class _MyLanQrDialogState extends State<_MyLanQrDialog> {
  final ValueNotifier<int> _revision = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    widget.onAttachRevisionNotifier(_revision);
  }

  @override
  void dispose() {
    widget.onDetachRevisionNotifier(_revision);
    _revision.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _revision,
      builder: (animCtx, _) {
        final snapshot = widget.resolveQrSnapshot();
        final String qrData = snapshot.qrData;
        final String shortCode = widget.resolveShortCode();
        final bool qrReady =
            qrData.isNotEmpty && utf8.encode(qrData).length <= 556;
        final bool isRefreshing = snapshot.isRefreshing;
        final double screenW = MediaQuery.sizeOf(animCtx).width;
        final double textScale = MediaQuery.textScalerOf(animCtx).scale(1.0);
        final double qrSize = math.min(208.0, math.max(150.0, screenW - 130.0));
        final bool stackActions = screenW < 340.0 || textScale >= 1.3;

        final Widget refreshBtn = Semantics(
          button: true,
          enabled: !isRefreshing,
          label: '刷新二维码',
          child: SpringPressable(
            key: const Key('sync_qr_dialog_refresh_btn'),
            onTap: isRefreshing
                ? null
                : () {
                    unawaited(widget.onRefresh());
                  },
            borderRadius: 12,
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: widget.theme.surfaceSecondary.withValues(
                  alpha: isRefreshing ? 0.55 : 1.0,
                ),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: widget.theme.cardBorderColor,
                  width: 0.7,
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.refresh_rounded,
                    size: 15,
                    color: widget.theme.textPrimary,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      isRefreshing ? '刷新中…' : '刷新二维码',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.bodyStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 13.2,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        final Widget closeBtn = Semantics(
          button: true,
          label: '关闭',
          child: SpringPressable(
            key: const Key('sync_qr_dialog_close_btn'),
            onTap: () {
              if (ModalRoute.of(animCtx)?.isCurrent == true) {
                Navigator.of(animCtx).pop();
              }
            },
            borderRadius: 12,
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: widget.theme.controlActiveBg,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '关闭',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.bodyStyle(
                  color: widget.theme.controlActiveFg,
                  fontSize: 13.2,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        );

        return Dialog(
          key: const Key('sync_my_lan_qr_dialog'),
          backgroundColor: widget.theme.paperFrameBg,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 24,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(
              color: widget.theme.cardBorderColor,
              width: widget.theme.cardBorderWidth,
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: widget.theme.accentSoft,
                        ),
                        child: Icon(
                          Icons.qr_code_2_rounded,
                          size: 18,
                          color: widget.theme.accent,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '我的连线码',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.sectionHeadingStyle(
                            color: widget.theme.textPrimary,
                            fontSize: 16.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  if (shortCode.isNotEmpty)
                    Text('连线短码 $shortCode', key: const Key('sync_local_lan_short_code'), textAlign: TextAlign.center),
                  Center(
                    child: qrReady
                        ? StandardQrCodeView(
                            key: const Key('lan_fallback_qr_card'),
                            data: qrData,
                            size: qrSize,
                            borderRadius: 16,
                            borderColor: widget.theme.cardBorderColor,
                            semanticsLabel: '我的连线二维码',
                          )
                        : Container(
                            key: const Key('lan_fallback_qr_card'),
                            width: qrSize,
                            height: qrSize,
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: widget.theme.surfaceSecondary.withValues(
                                alpha: 0.55,
                              ),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: widget.theme.cardBorderColor,
                                width: 0.7,
                              ),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: <Widget>[
                                Icon(
                                  Icons.wifi_find_rounded,
                                  size: 32,
                                  color: widget.theme.textSecondary,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  snapshot.statusText,
                                  key: const Key('sync_qr_dialog_status_text'),
                                  textAlign: TextAlign.center,
                                  style: ThemeTypography.editorialCaptionStyle(
                                    color: widget.theme.textSecondary,
                                    fontSize: 12,
                                    height: 1.45,
                                  ),
                                ),
                              ],
                            ),
                          ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '让 Ta 点击「扫码连线」扫一扫即可直连',
                    textAlign: TextAlign.center,
                    style: ThemeTypography.bodyStyle(
                      color: widget.theme.textSecondary,
                      fontSize: 13.2,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 18),
                  if (stackActions)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        refreshBtn,
                        const SizedBox(height: 8),
                        closeBtn,
                      ],
                    )
                  else
                    Row(
                      children: <Widget>[
                        Expanded(child: refreshBtn),
                        const SizedBox(width: 10),
                        Expanded(child: closeBtn),
                      ],
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
