part of '../couple_space_hub_page.dart';

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.theme,
    required this.label,
    required this.value,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: theme.surfaceSecondary.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.textSecondary,
              fontSize: 11.2,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.numeralStyle(
              color: theme.textPrimary,
              fontSize: 16.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _ChoiceCapsule extends StatelessWidget {
  const _ChoiceCapsule({
    super.key,
    required this.theme,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      label: label,
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 14,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: selected
                ? theme.controlActiveBg.withValues(alpha: enabled ? 1.0 : 0.45)
                : theme.surfaceSecondary.withValues(alpha: enabled ? 0.5 : 0.3),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? Colors.transparent : theme.cardBorderColor,
              width: 0.6,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(
                icon,
                size: 16,
                color: selected
                    ? theme.controlActiveFg.withValues(
                        alpha: enabled ? 1.0 : 0.65,
                      )
                    : theme.textSecondary,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: selected
                        ? theme.controlActiveFg.withValues(
                            alpha: enabled ? 1.0 : 0.65,
                          )
                        : (enabled ? theme.textPrimary : theme.textSecondary),
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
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

class _PrimaryActionButton extends StatelessWidget {
  const _PrimaryActionButton({
    super.key,
    required this.theme,
    required this.label,
    this.icon,
    this.backgroundColor,
    this.foregroundColor,
    required this.onTap,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final IconData? icon;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final bg = backgroundColor ?? theme.controlActiveBg;
    final fg = foregroundColor ?? theme.controlActiveFg;
    final enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 16,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: enabled ? bg : bg.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              if (icon != null) ...<Widget>[
                Icon(icon, size: 17, color: fg),
                const SizedBox(width: 7),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: fg,
                    fontSize: 14,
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

class _SecondaryActionButton extends StatelessWidget {
  const _SecondaryActionButton({
    super.key,
    required this.theme,
    required this.label,
    this.icon,
    required this.onTap,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 16,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: theme.surfaceSecondary.withValues(
              alpha: enabled ? 0.6 : 0.35,
            ),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: theme.cardBorderColor, width: 0.6),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              if (icon != null) ...<Widget>[
                Icon(
                  icon,
                  size: 17,
                  color: enabled ? theme.accent : theme.textSecondary,
                ),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: enabled ? theme.textPrimary : theme.textSecondary,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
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

class _PromiseBullet extends StatelessWidget {
  const _PromiseBullet({
    required this.theme,
    required this.icon,
    required this.text,
  });

  final AdaptivePhotoTheme theme;
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 17, color: theme.accent),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            text,
            style: ThemeTypography.bodyStyle(
              color: theme.textPrimary,
              fontSize: 13.2,
              height: 1.48,
            ),
          ),
        ),
      ],
    );
  }
}

/// 自适应容错 ISO/IEC 18004 标准二维码视图：
/// - `QrCodeEncoder` Version 18 容量上限：ECC-Q <= 394 B、ECC-M <= 560 B、ECC-L <= 718 B；
/// - 载荷 `<= 390 B` 时启用居中火漆微章（自动 ECC-Q 25% 容错）；
/// - 载荷在 `391..714 B` 区间时自动降档至无遮挡 ECC-M / ECC-L，确保 100% 合法可扫且绝不抛容量异常；
/// - 极端超长文本降级为「复制完整加密信物」提示卡。
class _AdaptiveStandardQrView extends StatelessWidget {
  const _AdaptiveStandardQrView({
    super.key,
    required this.data,
    required this.size,
    required this.theme,
    required this.centerSealColor,
    required this.centerSealSymbol,
    required this.semanticsLabel,
  });

  final String data;
  final double size;
  final AdaptivePhotoTheme theme;
  final Color centerSealColor;
  final String centerSealSymbol;
  final String semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final int byteLen = utf8.encode(data).length;
    if (byteLen > 714) {
      return Container(
        width: size,
        height: size,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: theme.cardSurfaceBg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: theme.cardBorderColor, width: 0.6),
        ),
        alignment: Alignment.center,
        child: Text(
          '加密信物较长（$byteLen B），请点下方「复制加密信物」发送给伴侣',
          textAlign: TextAlign.center,
          style: ThemeTypography.editorialCaptionStyle(
            color: theme.textSecondary,
            fontSize: 11.4,
            height: 1.45,
          ),
        ),
      );
    }
    final bool canShowSeal = byteLen <= 390;
    final QrErrorCorrectionLevel ecc = canShowSeal
        ? QrErrorCorrectionLevel.quartile
        : (byteLen <= 556
              ? QrErrorCorrectionLevel.medium
              : QrErrorCorrectionLevel.low);

    return StandardQrCodeView(
      data: data,
      size: size,
      errorCorrectionLevel: ecc,
      borderColor: theme.cardBorderColor,
      showCenterSeal: canShowSeal,
      centerSealColor: centerSealColor,
      centerSealSymbol: centerSealSymbol,
      semanticsLabel: semanticsLabel,
    );
  }
}

class _SealProgressRingPainter extends CustomPainter {
  const _SealProgressRingPainter({
    required this.progress,
    required this.trackColor,
    required this.progressColor,
  });

  final double progress;
  final Color trackColor;
  final Color progressColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) / 2) - 4.0;
    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..color = trackColor;
    canvas.drawCircle(center, radius, trackPaint);

    if (progress <= 0.001) return;
    final sweepPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.0
      ..strokeCap = StrokeCap.round
      ..color = progressColor;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      math.pi * 2 * progress.clamp(0.0, 1.0),
      false,
      sweepPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _SealProgressRingPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.trackColor != trackColor ||
        oldDelegate.progressColor != progressColor;
  }
}

class _PartnerReceiptInputSheetBody extends StatefulWidget {
  const _PartnerReceiptInputSheetBody({
    required this.theme,
    required this.expectedSpaceId,
    this.expectedChallengeCode = '',
  });

  final AdaptivePhotoTheme theme;
  final String expectedSpaceId;
  final String expectedChallengeCode;

  @override
  State<_PartnerReceiptInputSheetBody> createState() =>
      _PartnerReceiptInputSheetBodyState();
}

class _PartnerReceiptInputSheetBodyState
    extends State<_PartnerReceiptInputSheetBody> {
  final TextEditingController _receiptCtrl = TextEditingController();
  String? _errorText;
  bool _busy = false;

  @override
  void dispose() {
    _receiptCtrl.dispose();
    super.dispose();
  }

  Future<void> _scanReceipt() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _errorText = null;
    });
    String? scanned;
    try {
      scanned = await openQrScannerPage(
        context,
        theme: widget.theme,
        title: '扫描伴侣配对回执码',
        hint: '请对准伴侣屏幕上的「我的配对回执二维码」',
      );
    } catch (_) {
      if (mounted) {
        setState(() => _errorText = '无法打开相机扫码，请改用粘贴方式输入回执');
      }
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted || scanned == null || scanned.trim().isEmpty) return;
    _validateAndSubmit(scanned.trim());
  }

  Future<void> _pasteFromClipboard() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _errorText = null;
    });
    String text = '';
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      text = data?.text?.trim() ?? '';
    } catch (_) {
      if (mounted) {
        setState(() => _errorText = '读取剪贴板失败，请手动粘贴到下方输入框');
      }
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    if (text.isEmpty) {
      setState(() => _errorText = '剪贴板为空，请先复制伴侣发来的回执码');
      return;
    }
    _receiptCtrl.text = text;
    _validateAndSubmit(text);
  }

  void _validateAndSubmit(String raw) {
    if (_busy) return;
    final clean = raw.trim();
    if (clean.isEmpty) {
      setState(() => _errorText = '请扫码或粘贴伴侣的配对回执码');
      return;
    }
    final parsed = PartnerPairingReceipt.tryParseQrOrJson(clean);
    if (parsed == null) {
      setState(() => _errorText = '格式未识别，请确认复制了完整的伴侣配对回执');
      return;
    }
    if (parsed.spaceId != widget.expectedSpaceId) {
      setState(() => _errorText = '该回执不属于当前邀请的空间，请核对后重试');
      return;
    }
    if (widget.expectedChallengeCode.isNotEmpty &&
        parsed.challengeCode.trim() != widget.expectedChallengeCode.trim()) {
      setState(() => _errorText = '该回执核验口令与当前火漆邀请不一致，请让伴侣重新扫码');
      return;
    }
    setState(() => _busy = true);
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop(clean);
    } else if (mounted) {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: KeyboardAwareSheetWrapper(
        theme: widget.theme,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _PrimaryActionButton(
              key: const Key('scan_partner_receipt_btn'),
              theme: widget.theme,
              label: _busy ? '正在处理…' : '打开相机扫描伴侣回执码',
              icon: Icons.qr_code_scanner_rounded,
              onTap: _busy ? null : _scanReceipt,
            ),
            const SizedBox(height: 10),
            _SecondaryActionButton(
              key: const Key('clipboard_partner_receipt_btn'),
              theme: widget.theme,
              label: '从剪贴板一键粘贴回执',
              icon: Icons.content_paste_rounded,
              onTap: _busy ? null : _pasteFromClipboard,
            ),
            const SizedBox(height: 14),
            TextField(
              key: const Key('paste_partner_receipt_field'),
              controller: _receiptCtrl,
              enabled: !_busy,
              autocorrect: false,
              enableSuggestions: false,
              minLines: 2,
              maxLines: 4,
              onChanged: (_) {
                if (_errorText != null) {
                  setState(() => _errorText = null);
                }
              },
              style: ThemeTypography.monoMetaStyle(
                color: widget.theme.textPrimary,
                fontSize: 12.4,
              ),
              decoration: InputDecoration(
                labelText: '或手动粘贴加密回执',
                hintText: '粘贴伴侣发来的完整加密回执…',
                filled: true,
                fillColor: widget.theme.surfaceSecondary.withValues(
                  alpha: 0.45,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: widget.theme.cardBorderColor,
                    width: 0.6,
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: widget.theme.cardBorderColor,
                    width: 0.6,
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: widget.theme.accent,
                    width: 1.0,
                  ),
                ),
              ),
            ),
            if (_errorText != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                _errorText!,
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.dangerColor,
                  fontSize: 12,
                ),
              ),
            ],
            const SizedBox(height: 16),
            _PrimaryActionButton(
              key: const Key('submit_partner_receipt_btn'),
              theme: widget.theme,
              label: '核验回执并比对安全纹章',
              icon: Icons.verified_user_outlined,
              onTap: _busy ? null : () => _validateAndSubmit(_receiptCtrl.text),
            ),
          ],
        ),
      ),
    );
  }
}

class _AddDeviceSheetBody extends StatefulWidget {
  const _AddDeviceSheetBody({
    required this.store,
    required this.theme,
    required this.formattedCode,
    required this.authPayload,
    required this.hostContext,
    required this.iconForFormFactor,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final String formattedCode;
  final SameAccountDeviceAuthPayload? authPayload;
  final BuildContext hostContext;
  final IconData Function(DeviceFormFactor) iconForFormFactor;

  @override
  State<_AddDeviceSheetBody> createState() => _AddDeviceSheetBodyState();
}

class _AddDeviceSheetBodyState extends State<_AddDeviceSheetBody> {
  final TextEditingController _nameCtrl = TextEditingController(text: '我的横屏平板');
  DeviceFormFactor _selectedFactor = DeviceFormFactor.tablet;
  bool _submitting = false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  void _handleConfirmAddDevice() {
    if (_submitting) return;
    final devName = _nameCtrl.text.trim().isEmpty
        ? '我的${_selectedFactor.label}'
        : _nameCtrl.text.trim();
    setState(() => _submitting = true);
    try {
      widget.store.addMyAdditionalDevice(
        deviceName: devName,
        formFactor: _selectedFactor,
      );
    } on PairingExclusiveLockException catch (e) {
      if (mounted) setState(() => _submitting = false);
      if (widget.hostContext.mounted) {
        GlassToast.show(
          widget.hostContext,
          e.message,
          theme: widget.theme,
          icon: Icons.devices_other_rounded,
        );
      }
      return;
    } on SyncSecurityViolationException {
      if (mounted) setState(() => _submitting = false);
      if (widget.hostContext.mounted) {
        GlassToast.show(
          widget.hostContext,
          '设备名称包含受保护系统词，请更换后重试',
          theme: widget.theme,
          icon: Icons.shield_outlined,
        );
      }
      return;
    } catch (_) {
      if (mounted) setState(() => _submitting = false);
      if (widget.hostContext.mounted) {
        GlassToast.show(
          widget.hostContext,
          '绑定设备失败，请检查设备名称后重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
      return;
    }
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    } else if (mounted) {
      setState(() => _submitting = false);
    }
    if (widget.hostContext.mounted) {
      GlassToast.show(
        widget.hostContext,
        '已添加「$devName」，不占用伴侣成员名额',
        theme: widget.theme,
        icon: Icons.check_circle_outline_rounded,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final authPayload = widget.authPayload;
    final compactAuthQr = authPayload?.toCompactQrString();

    return SingleChildScrollView(
      child: KeyboardAwareSheetWrapper(
        theme: widget.theme,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: widget.theme.warmGoldInk.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: widget.theme.warmGoldInk.withValues(alpha: 0.35),
                  width: 0.6,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.shield_outlined,
                      size: 16,
                      color: widget.theme.warmGoldInk,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '此码含本空间主密钥，仅限本人第二台设备（5 分钟有效、一次性作废），新增设备将实时同步显示给伴侣。隐私暗室永远仅存于本机物理隔离区，绝不跨设备同步。',
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 11.6,
                        height: 1.45,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            OpticalSurfaceCard(
              theme: widget.theme,
              color: widget.theme.surfaceSecondary.withValues(
                alpha: widget.theme.isLight ? 0.55 : 0.72,
              ),
              padding: const EdgeInsets.all(14),
              suppressShadow: true,
              showRim: false,
              child: compactAuthQr != null
                  ? Column(
                      children: <Widget>[
                        _AdaptiveStandardQrView(
                          key: const Key('add_device_qr_widget'),
                          data: compactAuthQr,
                          size: 168,
                          theme: widget.theme,
                          centerSealColor: WaxSealStyle.crimsonSea.waxColor,
                          centerSealSymbol: '♡',
                          semanticsLabel: '同账号多设备授权标准二维码',
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '同账号多设备授权码（5 分钟有效 · 一次性作废）',
                          textAlign: TextAlign.center,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.theme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          widget.formattedCode,
                          key: const Key('add_device_auth_code'),
                          style: ThemeTypography.numeralStyle(
                            color: widget.theme.textPrimary,
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '在你的第二台设备（如横屏平板）点击「扫码 / 粘贴加入」扫描此码，即可导入空间主密钥且不占伴侣名额；隐私暗室永不跨设备同步。',
                          textAlign: TextAlign.center,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.theme.textSecondary,
                            fontSize: 11.5,
                            height: 1.45,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Semantics(
                          button: true,
                          label: '复制加密授权码（含空间主密钥）',
                          child: SpringPressable(
                            key: const Key('copy_add_device_payload_btn'),
                            onTap: () {
                              unawaited(
                                Clipboard.setData(
                                  ClipboardData(text: compactAuthQr),
                                ),
                              );
                              if (widget.hostContext.mounted) {
                                GlassToast.show(
                                  widget.hostContext,
                                  '已复制设备授权码（含空间主密钥，请仅用于本人设备并及时清理剪贴板）',
                                  theme: widget.theme,
                                  icon: Icons.copy_rounded,
                                );
                              }
                            },
                            borderRadius: 999,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minWidth: 44,
                                minHeight: 44,
                              ),
                              child: Align(
                                widthFactor: 1.0,
                                alignment: Alignment.center,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: widget.theme.cardSurfaceBg,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: widget.theme.cardBorderColor,
                                      width: 0.6,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Icon(
                                        Icons.copy_rounded,
                                        size: 13,
                                        color: widget.theme.accent,
                                      ),
                                      const SizedBox(width: 5),
                                      Flexible(
                                        child: Text(
                                          '复制加密授权码',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style:
                                              ThemeTypography.editorialCaptionStyle(
                                                color: widget.theme.textPrimary,
                                                fontSize: 11.8,
                                                fontWeight: FontWeight.w500,
                                              ),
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
                    )
                  : Row(
                      children: <Widget>[
                        Container(
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: widget.theme.accentSoft,
                          ),
                          child: Icon(
                            Icons.devices_other_rounded,
                            size: 22,
                            color: widget.theme.accent,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                '同账号多设备登记',
                                style: ThemeTypography.sectionHeadingStyle(
                                  color: widget.theme.textPrimary,
                                  fontSize: 14,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                widget.formattedCode,
                                key: const Key('add_device_auth_code'),
                                style: ThemeTypography.monoMetaStyle(
                                  color: widget.theme.accent,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '完成火漆配对后将自动生成跨设备标准扫码授权码；单人态也可先登记设备名称。隐私暗室永不跨设备同步。',
                                style: ThemeTypography.editorialCaptionStyle(
                                  color: widget.theme.textSecondary,
                                  fontSize: 11.4,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
            ),
            const SizedBox(height: 16),
            Text(
              '设备形态',
              style: ThemeTypography.editorialCaptionStyle(
                color: widget.theme.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children:
                  <DeviceFormFactor>[
                        DeviceFormFactor.tablet,
                        DeviceFormFactor.phone,
                        DeviceFormFactor.foldable,
                      ]
                      .map((factor) {
                        final selected = _selectedFactor == factor;
                        return _ChoiceCapsule(
                          key: Key('device_factor_${factor.storageValue}'),
                          theme: widget.theme,
                          label: factor.label,
                          icon: widget.iconForFormFactor(factor),
                          selected: selected,
                          onTap: _submitting
                              ? null
                              : () {
                                  unawaited(
                                    HapticsService.instance.trigger(
                                      HapticCue.glassSwitch,
                                    ),
                                  );
                                  setState(() {
                                    _selectedFactor = factor;
                                    if (_nameCtrl.text.trim().isEmpty ||
                                        _nameCtrl.text == '我的横屏平板' ||
                                        _nameCtrl.text == '我的备用手机' ||
                                        _nameCtrl.text == '我的折叠屏') {
                                      _nameCtrl.text = switch (factor) {
                                        DeviceFormFactor.tablet => '我的横屏平板',
                                        DeviceFormFactor.phone => '我的备用手机',
                                        DeviceFormFactor.foldable => '我的折叠屏',
                                        _ => '我的新设备',
                                      };
                                    }
                                  });
                                },
                        );
                      })
                      .toList(growable: false),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const Key('add_device_name_field'),
              controller: _nameCtrl,
              enabled: !_submitting,
              style: ThemeTypography.bodyStyle(color: widget.theme.textPrimary),
              decoration: InputDecoration(
                labelText: '设备名称',
                hintText: '例如：我的横屏平板',
                filled: true,
                fillColor: widget.theme.surfaceSecondary.withValues(
                  alpha: 0.45,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: widget.theme.cardBorderColor,
                    width: 0.6,
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: widget.theme.cardBorderColor,
                    width: 0.6,
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: widget.theme.accent,
                    width: 1.0,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 18),
            _PrimaryActionButton(
              key: const Key('confirm_add_device_btn'),
              theme: widget.theme,
              label: _submitting ? '正在绑定…' : '绑定这台设备',
              icon: Icons.devices_other_rounded,
              onTap: _submitting ? null : _handleConfirmAddDevice,
            ),
          ],
        ),
      ),
    );
  }
}
