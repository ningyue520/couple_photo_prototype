part of '../gallery_settings_sheet.dart';

class _LanMigrationCodeDialog extends StatefulWidget {
  const _LanMigrationCodeDialog({
    required this.invitation,
    required this.service,
    required this.theme,
  });

  final String invitation;
  final BackupArchiveService service;
  final AdaptivePhotoTheme theme;

  @override
  State<_LanMigrationCodeDialog> createState() => _LanMigrationCodeDialogState();
}

class _LanMigrationCodeDialogState extends State<_LanMigrationCodeDialog> {
  late final Stream<String> _status = Stream<void>.periodic(
    const Duration(milliseconds: 750),
    (_) {},
  ).asyncMap((_) => widget.service.lanMigrationStatus());

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<String>(
      stream: _status,
      initialData: 'waiting',
      builder: (context, snapshot) {
        final status = snapshot.hasError ? 'failure' : snapshot.data;
        final waiting = status == 'waiting';
        final sending = status == 'sending';
        final message = switch (status) {
          'waiting' => '请用新手机扫描。换机码两分钟内有效，请当面使用。',
          'sending' => '正在加密直传。请让两台手机保持在换机页面。',
          'success' => '新手机已完成接收与校验。',
          'cancelled' => '换机已取消。',
          'failure:migration_missing_originals' => BackupArchiveService.describeError('migration_missing_originals'),
          'failure:migration_missing_voice' => BackupArchiveService.describeError('migration_missing_voice'),
          _ => '未收到新手机的完成确认，请检查新机结果。',
        };
        return AlertDialog(
          title: const Text('面对面换机'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (waiting)
                  StandardQrCodeView(
                    data: widget.invitation,
                    size: 192,
                    borderColor: widget.theme.cardBorderColor,
                    semanticsLabel: '一次性换机码',
                  ),
                if (sending) const LinearProgressIndicator(),
                const SizedBox(height: 12),
                Text(message),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(waiting || sending ? '取消' : '完成'),
            ),
          ],
        );
      },
    );
  }
}

/// 独立生命周期管理的「导出整库备份选项与密码」二合一轻量弹窗：
/// 将「备份加密」与「包含隐私暗室」从主设置列表收纳至导出瞬间，去除生硬技术术语，
/// 且确保输入口令原样透传（绝不 `.trim()`）。
class _BackupExportDialog extends StatefulWidget {
  const _BackupExportDialog({
    required this.theme,
    required this.vaultInitialized,
    required this.initialEncrypt,
    required this.initialIncludeVault,
  });

  final AdaptivePhotoTheme theme;
  final bool vaultInitialized;
  final bool initialEncrypt;
  final bool initialIncludeVault;

  @override
  State<_BackupExportDialog> createState() => _BackupExportDialogState();
}

class _BackupExportDialogState extends State<_BackupExportDialog> {
  late final TextEditingController _passCtrl;
  late final TextEditingController _confirmCtrl;
  late bool _encrypt;
  late bool _includeVault;
  bool _obscure = true;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _passCtrl = TextEditingController();
    _confirmCtrl = TextEditingController();
    _encrypt = widget.initialEncrypt || widget.initialIncludeVault;
    _includeVault = widget.vaultInitialized && widget.initialIncludeVault;
  }

  @override
  void dispose() {
    _passCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  void _handleConfirm() {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final needPassphrase = _encrypt || _includeVault;
    if (!needPassphrase) {
      Navigator.of(context).pop((
        confirmed: true,
        passphrase: null,
        includeVault: false,
      ));
      return;
    }
    final p1 = _passCtrl.text;
    final p2 = _confirmCtrl.text;
    if (p1.length < 4) {
      setState(() => _errorText = '密码至少需要 4 个字符');
      return;
    }
    if (p1 != p2) {
      setState(() => _errorText = '两次输入的密码不一致，请核对');
      return;
    }
    Navigator.of(context).pop((
      confirmed: true,
      passphrase: p1,
      includeVault: _includeVault,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final needPassphrase = _encrypt || _includeVault;
    return AlertDialog(
      key: const Key('backup_export_passphrase_dialog'),
      scrollable: true,
      insetPadding: _adaptiveSettingsDialogInsetPadding(context),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
      backgroundColor: theme.paperFrameBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      title: Text(
        '导出整库备份',
        style: ThemeTypography.titleStyle(
          color: theme.textPrimary,
          fontSize: 17,
          letterSpacing: theme.pack.titleLetterSpacing * 0.6,
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color: theme.cardSurfaceBg,
              border: Border.all(
                color: theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '为备份设置密码',
                            style: AppTheme.bodyStyle.copyWith(
                              fontSize: 13.2,
                              fontWeight: FontWeight.w500,
                              color: theme.textPrimary,
                            ),
                          ),
                          Text(
                            '防止他人打开导出的备份文件',
                            style: AppTheme.secondaryMetaStyle.copyWith(
                              fontSize: 11.2,
                              color: theme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    PureSwitch(
                      switchKey: const Key('backup_export_encrypt_switch'),
                      value: _encrypt,
                      theme: theme,
                      onChanged: (enabled) {
                        V3HapticsBridge.trigger('light_tap');
                        setState(() {
                          _encrypt = enabled;
                          if (!enabled) {
                            _includeVault = false;
                          }
                          _errorText = null;
                        });
                      },
                    ),
                  ],
                ),
                if (widget.vaultInitialized) ...<Widget>[
                  Divider(height: 12, color: theme.dividerColor),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              '同时备份隐私暗室',
                              style: AppTheme.bodyStyle.copyWith(
                                fontSize: 13.2,
                                fontWeight: FontWeight.w500,
                                color: theme.textPrimary,
                              ),
                            ),
                            Text(
                              '将自动开启备份密码保护',
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 11.2,
                                color: theme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      PureSwitch(
                        switchKey:
                            const Key('backup_export_include_vault_switch'),
                        value: _includeVault,
                        theme: theme,
                        onChanged: (enabled) {
                          V3HapticsBridge.trigger('light_tap');
                          setState(() {
                            _includeVault = enabled;
                            if (enabled) {
                              _encrypt = true;
                            }
                            _errorText = null;
                          });
                        },
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (needPassphrase) ...<Widget>[
            const SizedBox(height: 12),
            Text(
              _includeVault
                  ? '本次备份将包含隐私暗室照片，恢复时需输入下方密码。请务必牢记，遗忘无法找回。'
                  : '备份文件将加密保存，恢复时需输入此密码。请务必牢记。',
              style: AppTheme.secondaryMetaStyle.copyWith(
                fontSize: 11.8,
                height: 1.45,
                color: theme.textSecondary,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('backup_export_passphrase_field'),
              controller: _passCtrl,
              obscureText: _obscure,
              cursorColor: theme.accent,
              style: TextStyle(color: theme.textPrimary),
              decoration: InputDecoration(
                labelText: '备份密码（至少 4 位）',
                labelStyle: TextStyle(color: theme.textSecondary),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: theme.cardBorderColor),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: theme.accent),
                ),
                suffixIcon: IconButton(
                  onPressed: () => setState(() => _obscure = !_obscure),
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 18,
                    color: theme.textSecondary,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('backup_export_passphrase_confirm_field'),
              controller: _confirmCtrl,
              obscureText: _obscure,
              cursorColor: theme.accent,
              onSubmitted: (_) => _handleConfirm(),
              style: TextStyle(color: theme.textPrimary),
              decoration: InputDecoration(
                labelText: '再次输入确认密码',
                labelStyle: TextStyle(color: theme.textSecondary),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: theme.cardBorderColor),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: theme.accent),
                ),
              ),
            ),
          ] else ...<Widget>[
            const SizedBox(height: 10),
            Text(
              '备份文件包含相册与照片，将保存到你指定的设备文件夹中。',
              style: AppTheme.secondaryMetaStyle.copyWith(
                fontSize: 11.8,
                height: 1.45,
                color: theme.textSecondary,
              ),
            ),
          ],
          if (_errorText != null) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              _errorText!,
              style: AppTheme.secondaryMetaStyle.copyWith(
                fontSize: 12,
                color: theme.dangerColor,
              ),
            ),
          ],
        ],
      ),
      actions: <Widget>[
        GalleryModalActionRow(
          theme: theme,
          secondaryLabel: '取消',
          onSecondary: () {
            if (ModalRoute.of(context)?.isCurrent != true) return;
            Navigator.of(context).pop(null);
          },
          primaryKey: const Key('backup_export_passphrase_confirm_btn'),
          primaryLabel: needPassphrase ? '加密导出' : '开始导出',
          onPrimary: _handleConfirm,
        ),
      ],
    );
  }
}

/// 独立生命周期管理的「解锁加密备份口令」弹窗，确保 TextEditingController 随弹窗彻底退场后再释放。
class _UnlockBackupPassphraseDialog extends StatefulWidget {
  const _UnlockBackupPassphraseDialog({
    required this.theme,
    required this.backupService,
    required this.targetId,
  });

  final AdaptivePhotoTheme theme;
  final BackupArchiveService backupService;
  final String targetId;

  @override
  State<_UnlockBackupPassphraseDialog> createState() =>
      _UnlockBackupPassphraseDialogState();
}

class _UnlockBackupPassphraseDialogState
    extends State<_UnlockBackupPassphraseDialog> {
  late final TextEditingController _passCtrl;
  bool _obscure = true;
  bool _verifying = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _passCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_verifying) return;
    final entered = _passCtrl.text;
    if (entered.isEmpty) {
      setState(() => _errorText = '请输入备份加密口令');
      return;
    }
    setState(() {
      _verifying = true;
      _errorText = null;
    });
    var popped = false;
    try {
      final unlocked = await widget.backupService.unlockInspectBackup(
        widget.targetId,
        entered,
      );
      if (!mounted) return;
      if (unlocked.status == BackupOpStatus.ready &&
          !unlocked.requiresPassphrase) {
        if (ModalRoute.of(context)?.isCurrent == true) {
          popped = true;
          Navigator.of(context).pop((info: unlocked, passphrase: entered));
        }
        return;
      }
      setState(() {
        _errorText = BackupArchiveService.describeError(
          unlocked.errorCode ?? 'wrong_passphrase',
        );
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _errorText = '口令校验失败，请检查备份文件后重试';
      });
    } finally {
      if (mounted && !popped && _verifying) {
        setState(() => _verifying = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    return PopScope(
      canPop: !_verifying,
      child: AlertDialog(
        key: const Key('backup_unlock_passphrase_dialog'),
        scrollable: true,
        insetPadding: _adaptiveSettingsDialogInsetPadding(context),
        actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        backgroundColor: theme.paperFrameBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        title: Text(
          '输入备份密码',
          style: ThemeTypography.titleStyle(
            color: theme.textPrimary,
            fontSize: 17,
            letterSpacing: theme.pack.titleLetterSpacing * 0.6,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              '该备份文件已设置密码保护，输入正确密码后即可预览内容并确认恢复。',
              style: AppTheme.secondaryMetaStyle.copyWith(
                fontSize: 12,
                height: 1.45,
                color: theme.textSecondary,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('backup_unlock_passphrase_field'),
              controller: _passCtrl,
              obscureText: _obscure,
              enabled: !_verifying,
              cursorColor: theme.accent,
              onSubmitted: (_) => unawaited(_submit()),
              style: TextStyle(color: theme.textPrimary),
              decoration: InputDecoration(
                labelText: '备份密码',
                labelStyle: TextStyle(color: theme.textSecondary),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: theme.cardBorderColor),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: theme.accent),
                ),
                suffixIcon: IconButton(
                  onPressed: () => setState(() => _obscure = !_obscure),
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 18,
                    color: theme.textSecondary,
                  ),
                ),
              ),
            ),
            if (_errorText != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                _errorText!,
                style: AppTheme.secondaryMetaStyle.copyWith(
                  fontSize: 12,
                  color: theme.dangerColor,
                ),
              ),
            ],
          ],
        ),
        actions: <Widget>[
          GalleryModalActionRow(
            theme: theme,
            secondaryLabel: '取消',
            onSecondary: _verifying
                ? null
                : () {
                    if (ModalRoute.of(context)?.isCurrent != true) return;
                    Navigator.of(context).pop(null);
                  },
            primaryKey: const Key('backup_unlock_submit_btn'),
            primaryLabel: _verifying ? '校验中…' : '解锁预览',
            onPrimary: _verifying ? null : () => unawaited(_submit()),
          ),
        ],
      ),
    );
  }
}
