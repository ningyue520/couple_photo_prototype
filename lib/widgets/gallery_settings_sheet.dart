import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../services/backup_archive_service.dart';
import '../services/diagnostic_log_service.dart';
import '../services/media_import_service.dart';
import '../services/memory_interaction_store.dart';
import '../theme/app_theme.dart';
import 'glass_toast.dart';
import 'liquid_glass.dart';
import 'spring_pressable.dart';

/// 弹出「画廊设置与离线换机」液态玻璃底部面板：
/// - 省空间高清模式开关（实时持久化至 [AlbumLibraryStore]）
/// - 离线整库 `.withyou` 导出（先刷盘再流式打包，带进度反馈）
/// - 预览校验后原子恢复（二次确认清单、取消清理暂存、成功后双库重载）
Future<void> showGallerySettingsSheet(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  required AdaptivePhotoTheme theme,
  VoidCallback? onRestored,
  BackupArchiveService? backupService,
}) {
  V3HapticsBridge.trigger('light_tap');
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      return _GallerySettingsSheetContent(
        hostContext: context,
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        theme: theme,
        onRestored: onRestored,
        backupService: backupService ?? BackupArchiveService.instance,
      );
    },
  );
}

class _GallerySettingsSheetContent extends StatefulWidget {
  const _GallerySettingsSheetContent({
    required this.hostContext,
    required this.libraryStore,
    required this.interactionStore,
    required this.theme,
    required this.backupService,
    this.onRestored,
  });

  final BuildContext hostContext;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final AdaptivePhotoTheme theme;
  final BackupArchiveService backupService;
  final VoidCallback? onRestored;

  @override
  State<_GallerySettingsSheetContent> createState() =>
      _GallerySettingsSheetContentState();
}

class _GallerySettingsSheetContentState
    extends State<_GallerySettingsSheetContent> {
  StreamSubscription<BackupProgress>? _progressSub;
  BackupProgress? _progress;
  String? _activePhaseLabel;
  bool _busy = false;
  int _versionTapCount = 0;
  DateTime? _lastVersionTapAt;
  bool _copyingDiagnostics = false;
  bool _popped = false;

  void _popSafely() {
    if (_popped || _busy || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _popped = true;
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _cancelProgressSubscription();
    super.dispose();
  }

  void _cancelProgressSubscription() {
    final sub = _progressSub;
    _progressSub = null;
    if (sub != null) {
      try {
        unawaited(sub.cancel().catchError((Object _) {}));
      } catch (_) {}
    }
  }

  void _showToast(String message, {IconData? icon}) {
    final targetContext = widget.hostContext.mounted
        ? widget.hostContext
        : (mounted ? context : null);
    if (targetContext == null) return;
    GlassToast.show(
      targetContext,
      message,
      theme: widget.theme,
      icon: icon,
    );
  }

  Future<T> _runWithBackupProgress<T>({
    required String phase,
    required String label,
    required Future<T> Function() action,
  }) async {
    _cancelProgressSubscription();
    if (mounted) {
      setState(() {
        _busy = true;
        _activePhaseLabel = label;
        _progress = null;
      });
    }
    _progressSub = widget.backupService.watchProgress().listen((event) {
      if (!mounted || !_busy) return;
      if (event.phase == phase || event.phase.isEmpty) {
        setState(() {
          _progress = event;
        });
      }
    });

    try {
      return await action();
    } finally {
      _cancelProgressSubscription();
      if (mounted) {
        setState(() {
          _busy = false;
          _activePhaseLabel = null;
          _progress = null;
        });
      }
    }
  }

  Future<void> _handleExportBackup() async {
    if (_busy) return;
    V3HapticsBridge.trigger('light_tap');

    late final BackupExportResult res;
    try {
      res = await _runWithBackupProgress<BackupExportResult>(
        phase: 'export',
        label: '正在导出整库备份…',
        action: () async {
          await widget.libraryStore.flushChanges();
          await widget.interactionStore.flush();
          return widget.backupService.exportBackup();
        },
      );
    } catch (_) {
      _showToast(
        '保存当前相册快照失败，请稍后重试',
        icon: Icons.error_outline_rounded,
      );
      return;
    }

    if (res.status == BackupOpStatus.cancelled) return;
    if (res.status == BackupOpStatus.success) {
      V3HapticsBridge.trigger('heart_bloom');
      final audioSuffix = res.customAudioCount > 0
          ? ' · 含 ${res.customAudioCount} 首专属配乐'
          : '';
      _showToast(
        '已导出 ${res.albumCount} 本相册 · ${res.photoCount} 张照片（含 ${res.motionPhotoCount} 张动态）$audioSuffix',
        icon: Icons.check_circle_outline_rounded,
      );
      return;
    }
    _showToast(
      BackupArchiveService.describeError(res.errorCode),
      icon: Icons.error_outline_rounded,
    );
  }

  Future<void> _handleRestoreBackup() async {
    if (_busy) return;
    V3HapticsBridge.trigger('light_tap');

    late final BackupInspectResult info;
    try {
      info = await _runWithBackupProgress<BackupInspectResult>(
        phase: 'inspect',
        label: '正在校验备份包…',
        action: widget.backupService.inspectBackup,
      );
    } catch (_) {
      _showToast(
        '读取备份包时发生异常，请重试',
        icon: Icons.error_outline_rounded,
      );
      return;
    }
    if (!mounted) {
      if (info.status == BackupOpStatus.ready && info.sessionId != null) {
        unawaited(widget.backupService.cancelRestore(info.sessionId!));
      }
      return;
    }
    if (info.status == BackupOpStatus.cancelled) return;
    if (info.status != BackupOpStatus.ready || info.sessionId == null) {
      _showToast(
        BackupArchiveService.describeError(info.errorCode),
        icon: Icons.error_outline_rounded,
      );
      return;
    }

    final sessionId = info.sessionId!;
    final confirmed = await _showRestorePreviewDialog(info);
    if (confirmed != true) {
      await widget.backupService.cancelRestore(sessionId);
      return;
    }
    if (!mounted) {
      await widget.backupService.cancelRestore(sessionId);
      return;
    }

    late final ({BackupRestoreResult result, bool reloadFailed}) outcome;
    try {
      outcome = await _runWithBackupProgress<
          ({BackupRestoreResult result, bool reloadFailed})>(
        phase: 'restore',
        label: '正在原子恢复画廊…',
        action: () async {
          final restoreRes = await widget.backupService.commitRestore(sessionId);
          if (restoreRes.status != BackupOpStatus.success) {
            return (result: restoreRes, reloadFailed: false);
          }
          if (mounted) {
            setState(() {
              _activePhaseLabel = '正在载入恢复后的画廊…';
            });
          }
          try {
            await Future.wait<void>(<Future<void>>[
              widget.libraryStore.reloadFromDisk(),
              widget.interactionStore.reloadFromDisk(),
            ]);
            return (result: restoreRes, reloadFailed: false);
          } catch (_) {
            return (result: restoreRes, reloadFailed: true);
          }
        },
      );
    } catch (_) {
      _showToast(
        '恢复过程中发生异常，原图库已完整保留',
        icon: Icons.error_outline_rounded,
      );
      return;
    }

    final restoreRes = outcome.result;
    if (restoreRes.status == BackupOpStatus.cancelled) return;
    if (restoreRes.status != BackupOpStatus.success) {
      _showToast(
        '${BackupArchiveService.describeError(restoreRes.errorCode)}，原图库已完整保留',
        icon: Icons.error_outline_rounded,
      );
      return;
    }

    if (outcome.reloadFailed) {
      _showToast(
        '备份已写入，重新载入画廊时遇到异常，请重启应用查看',
        icon: Icons.warning_amber_rounded,
      );
      return;
    }

    widget.onRestored?.call();
    V3HapticsBridge.trigger('heart_bloom');
    _popSafely();
    final audioSuffix = info.customAudioCount > 0
        ? ' · 含 ${info.customAudioCount} 首专属配乐'
        : '';
    _showToast(
      '已恢复 ${info.albumCount} 本相册 · ${info.photoCount} 张照片（含 ${info.motionPhotoCount} 张动态）$audioSuffix',
      icon: Icons.check_circle_outline_rounded,
    );
  }

  Future<void> _handleVersionTap() async {
    if (_copyingDiagnostics) return;
    final now = DateTime.now();
    if (_lastVersionTapAt == null ||
        now.difference(_lastVersionTapAt!) > const Duration(seconds: 2)) {
      _versionTapCount = 1;
    } else {
      _versionTapCount++;
    }
    _lastVersionTapAt = now;
    if (_versionTapCount < 5) return;

    _versionTapCount = 0;
    _copyingDiagnostics = true;
    try {
      final summary = await DiagnosticLogService.instance.buildSanitizedSummary(
        fetchNative: MediaImportService.instance.fetchNativeDiagnostics,
      );
      await Clipboard.setData(ClipboardData(text: summary));
      V3HapticsBridge.trigger('glass_switch');
      _showToast(
        '已复制脱敏诊断摘要',
        icon: Icons.check_circle_outline_rounded,
      );
    } catch (_) {
      _showToast(
        '复制诊断摘要失败，请稍后重试',
        icon: Icons.error_outline_rounded,
      );
    } finally {
      _copyingDiagnostics = false;
    }
  }

  Future<bool?> _showRestorePreviewDialog(BackupInspectResult info) {
    final theme = widget.theme;
    final metaParts = <String>[];
    if (info.exportedAtMs != null && info.exportedAtMs! > 0) {
      final dt = DateTime.fromMillisecondsSinceEpoch(info.exportedAtMs!);
      final y = dt.year.toString().padLeft(4, '0');
      final m = dt.month.toString().padLeft(2, '0');
      final d = dt.day.toString().padLeft(2, '0');
      metaParts.add('备份于 $y.$m.$d');
    }
    if (info.estimatedBytes != null && info.estimatedBytes! > 0) {
      final mb = (info.estimatedBytes! / (1024 * 1024)).toStringAsFixed(1);
      metaParts.add('约 $mb MB');
    }

    final previewSummary = info.customAudioCount > 0
        ? '将恢复 ${info.albumCount} 本相册 · ${info.photoCount} 张照片（含 ${info.motionPhotoCount} 张动态照片）· ${info.customAudioCount} 首专属配乐 · ${info.whisperCount} 条悄悄话（会替换当前画廊内容）'
        : '将恢复 ${info.albumCount} 本相册 · ${info.photoCount} 张照片（含 ${info.motionPhotoCount} 张动态照片）· ${info.whisperCount} 条悄悄话（会替换当前画廊内容）';

    return showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        key: const Key('backup_restore_preview_dialog'),
        backgroundColor: theme.surfaceSecondary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: theme.cardBorderColor),
        ),
        title: Text(
          '确认从备份恢复画廊？',
          style: AppTheme.chapterQuoteStyle.copyWith(
            fontSize: 17,
            color: theme.textPrimary,
          ),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                previewSummary,
                style: AppTheme.bodyStyle.copyWith(
                  fontSize: 13.8,
                  height: 1.5,
                  color: theme.textPrimary,
                ),
              ),
              if (metaParts.isNotEmpty) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  metaParts.join(' · '),
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    fontSize: 12,
                    color: theme.accent,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Text(
                '恢复前将自动校验完整性；若中途异常将完整回滚，保留现有画廊。',
                style: AppTheme.secondaryMetaStyle.copyWith(
                  fontSize: 12,
                  color: theme.textSecondary,
                ),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () {
              if (ModalRoute.of(dCtx)?.isCurrent != true) return;
              Navigator.of(dCtx).pop(false);
            },
            child: Text(
              '取消',
              style: TextStyle(color: theme.textSecondary),
            ),
          ),
          TextButton(
            key: const Key('backup_restore_confirm_btn'),
            onPressed: () {
              if (ModalRoute.of(dCtx)?.isCurrent != true) return;
              Navigator.of(dCtx).pop(true);
            },
            child: Text(
              '确认恢复',
              style: TextStyle(
                color: theme.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final maxSheetHeight = (screenHeight * 0.85).clamp(260.0, 680.0);

    return PopScope(
      canPop: !_busy,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onVerticalDragStart: _busy ? (_) {} : null,
        onVerticalDragUpdate: _busy ? (_) {} : null,
        child: AnimatedBuilder(
        animation: widget.libraryStore,
        builder: (context, _) {
          final spaceSaver = widget.libraryStore.spaceSaverEnabled;
          return SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(12, 0, 12, safeBottom > 0 ? 8 : 12),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxSheetHeight),
                child: LiquidGlassContainer(
                  theme: theme,
                  fillColor: theme.glassFillElevated,
                  borderRadius: 28,
                  blurSigma: 12,
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Center(
                        child: Container(
                          width: 36,
                          height: 3.5,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(99),
                            color: theme.textSecondary.withValues(alpha: 0.35),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              '画廊设置与离线换机',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.chapterQuoteStyle.copyWith(
                                fontSize: 17.5,
                                fontWeight: FontWeight.w500,
                                color: theme.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Semantics(
                            button: true,
                            label: '关闭设置',
                            child: SpringPressable(
                              onTap: _busy ? () {} : _popSafely,
                              borderRadius: 999,
                              rippleColor: theme.accent,
                              child: Container(
                                width: 30,
                                height: 30,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: theme.cardSurfaceBg,
                                  border: Border.all(
                                    color: theme.cardBorderColor,
                                  ),
                                ),
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 16,
                                  color: _busy
                                      ? theme.textSecondary
                                          .withValues(alpha: 0.4)
                                      : theme.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Flexible(
                        child: SingleChildScrollView(
                          physics: const BouncingScrollPhysics(),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              if (_busy) ...<Widget>[
                                _buildProgressBanner(theme),
                                const SizedBox(height: 12),
                              ],
                              _buildLibraryOverviewBar(theme),
                              const SizedBox(height: 14),
                              _buildSectionTitle('存储优化', theme),
                              const SizedBox(height: 8),
                              Container(
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  12,
                                  10,
                                  12,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(18),
                                  color: theme.cardSurfaceBg,
                                  border: Border.all(
                                    color: theme.cardBorderColor,
                                  ),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: <Widget>[
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: <Widget>[
                                          Text(
                                            '省空间高清模式（新导入超大图限边 3840px · Q92）',
                                            style: AppTheme.bodyStyle.copyWith(
                                              fontSize: 13.5,
                                              fontWeight: FontWeight.w500,
                                              color: theme.textPrimary,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            '默认关闭保留原图；动态照片与动图自动原样无损保留',
                                            style: AppTheme.secondaryMetaStyle
                                                .copyWith(
                                              fontSize: 11.8,
                                              color: theme.textSecondary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Switch(
                                      key: const Key(
                                        'settings_space_saver_switch',
                                      ),
                                      value: spaceSaver,
                                      activeTrackColor: theme.accent,
                                      activeThumbColor: theme.onAccent,
                                      onChanged: _busy
                                          ? null
                                          : (enabled) {
                                              V3HapticsBridge.trigger(
                                                'light_tap',
                                              );
                                              widget.libraryStore
                                                  .setSpaceSaverEnabled(
                                                enabled,
                                              );
                                            },
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 16),
                              _buildSectionTitle('离线换机与整库备份', theme),
                              const SizedBox(height: 8),
                              _buildActionTile(
                                key: const Key('settings_export_backup_btn'),
                                icon: Icons.archive_outlined,
                                title: '导出整库备份（.withyou）',
                                subtitle: '备份包内含私密照片与悄悄话，请妥善保存',
                                theme: theme,
                                disabled: _busy,
                                onTap: _handleExportBackup,
                              ),
                              const SizedBox(height: 10),
                              _buildActionTile(
                                key: const Key('settings_restore_backup_btn'),
                                icon: Icons.restore_page_outlined,
                                title: '从备份恢复',
                                subtitle: '校验并预览内容后替换当前画廊，失败自动回滚',
                                theme: theme,
                                disabled: _busy,
                                onTap: _handleRestoreBackup,
                              ),
                              const SizedBox(height: 14),
                              Center(
                                child: GestureDetector(
                                  key: const Key('settings_version_footer'),
                                  behavior: HitTestBehavior.opaque,
                                  onTap: _handleVersionTap,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                      vertical: 6,
                                    ),
                                    child: Text(
                                      '与你同框 · V7.0',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          AppTheme.secondaryMetaStyle.copyWith(
                                        fontSize: 11.5,
                                        letterSpacing: 1.0,
                                        color: theme.textSecondary.withValues(
                                          alpha: 0.72,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
      ),
    );
  }

  Widget _buildLibraryOverviewBar(AdaptivePhotoTheme theme) {
    final albumCount = widget.libraryStore.albums.length;
    final photoCount = widget.libraryStore.allPhotoEntries().length;
    final motionCount = widget.libraryStore.motionPhotoCount;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: theme.paperFrameBg,
        border: Border.all(color: theme.cardBorderColor),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.auto_stories_outlined, size: 16, color: theme.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '$albumCount 本影集 · $photoCount 帧回忆 · $motionCount 帧动态',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.secondaryMetaStyle.copyWith(
                fontSize: 12,
                color: theme.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTitle(String label, AdaptivePhotoTheme theme) {
    return Padding(
      padding: const EdgeInsets.only(left: 2),
      child: Text(
        label,
        style: AppTheme.eyebrowStyle.copyWith(
          fontSize: 11,
          letterSpacing: 1.4,
          color: theme.textSecondary,
        ),
      ),
    );
  }

  Widget _buildProgressBanner(AdaptivePhotoTheme theme) {
    final progress = _progress;
    final label = _activePhaseLabel ?? '正在处理备份…';
    final detail = progress != null && progress.total > 0
        ? '${progress.processed} / ${progress.total}'
        : '请保持应用在前台';

    return Container(
      key: const Key('backup_progress_banner'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: theme.accent.withValues(alpha: theme.isLight ? 0.10 : 0.16),
        border: Border.all(
          color: theme.accent.withValues(alpha: 0.35),
          width: 0.6,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.bodyStyle.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: theme.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                detail,
                style: AppTheme.secondaryMetaStyle.copyWith(
                  fontSize: 11.5,
                  color: theme.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              minHeight: 4.5,
              value: progress != null && progress.total > 0
                  ? progress.fraction
                  : null,
              color: theme.accent,
              backgroundColor: theme.dividerColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionTile({
    required Key key,
    required IconData icon,
    required String title,
    required String subtitle,
    required AdaptivePhotoTheme theme,
    required bool disabled,
    required VoidCallback onTap,
  }) {
    return Opacity(
      opacity: disabled ? 0.55 : 1.0,
      child: SpringPressable(
        key: key,
        onTap: disabled ? () {} : onTap,
        borderRadius: 18,
        pressedScale: 0.985,
        rippleColor: theme.accent,
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            color: theme.cardSurfaceBg,
            border: Border.all(color: theme.cardBorderColor),
          ),
          child: Row(
            children: <Widget>[
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.accent.withValues(
                    alpha: theme.isLight ? 0.12 : 0.20,
                  ),
                ),
                child: Icon(icon, size: 19, color: theme.accent),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title,
                      style: AppTheme.bodyStyle.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: theme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2.5),
                    Text(
                      subtitle,
                      style: AppTheme.secondaryMetaStyle.copyWith(
                        fontSize: 11.8,
                        color: theme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.chevron_right_rounded,
                size: 19,
                color: theme.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
