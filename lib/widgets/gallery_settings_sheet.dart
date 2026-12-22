import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/couple_space_model.dart';
import '../pages/couple_co_manage_center_page.dart';
import '../pages/qr_scanner_page.dart';
import '../pages/trash_bin_page.dart';
import '../pages/vault_gate_page.dart';
import '../pages/wax_envelope_unseal_page.dart';
import '../services/album_library_store.dart';
import '../services/backup_archive_service.dart';
import '../services/diagnostic_log_service.dart';
import '../services/duplicate_photo_merge_service.dart';
import '../services/background_import_coordinator.dart';
import '../services/import_report_history_store.dart';
import '../services/guest_showcase_lock_controller.dart';
import '../services/media_import_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/motion_playback_preferences.dart';
import 'settings/settings_storage_slim_sheet.dart';
import 'settings/settings_vision_health_tile.dart';
import 'v124/v124_import_triage_sheet.dart';
import 'v124/v124_storage_cleanup_panel.dart';
import '../services/offline_vision_service.dart';
import '../services/rituals_store.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/wakelock_service.dart';
import '../services/vault_store.dart';
import '../services/voice_note_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../utils/qr_code_encoder.dart';
import 'gallery_modal_sheet.dart';
import 'gallery_page_route.dart';
import 'glass_toast.dart';
import 'optical_surface_card.dart';
import 'pure_switch.dart';
import 'settings/settings_quick_hub.dart';
import 'spring_pressable.dart';
import 'widget_studio_sheet.dart';

part 'settings/settings_backup_dialogs.dart';
part 'settings/settings_lan_migration_sheet.dart';

EdgeInsets _adaptiveSettingsDialogInsetPadding(BuildContext context) {
  final Size size = MediaQuery.sizeOf(context);
  if (size.width < 380.0 || size.height < 520.0) {
    return const EdgeInsets.symmetric(horizontal: 16, vertical: 12);
  }
  return const EdgeInsets.symmetric(horizontal: 32, vertical: 20);
}

/// 弹出「画廊设置与离线换机」自适应弹层：
/// - 节省手机空间开关（实时持久化至 [AlbumLibraryStore]）
/// - 离线整库备份导出（支持密码加密保护与暗室分舱）
/// - 预览校验后两阶段原子恢复（支持加密包解锁、暗室保留与 P0-1 排他冻结重载）
/// - 存储与隐私：30 天回收站、隐私暗室、防截屏保护、清理残留缓存与底部折叠高级维护
Future<void> showGallerySettingsSheet(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  required AdaptivePhotoTheme theme,
  VoidCallback? onRestored,
  BackupArchiveService? backupService,
  VaultStore? vaultStore,
  RitualsStore? ritualsStore,
  CoupleSpaceStore? coupleSpaceStore,
  CoupleLibraryBridge? coupleLibraryBridge,
  MediaImportService? mediaService,
  VoidCallback? onOpenTrashBin,
  VoidCallback? onOpenVault,
  VoidCallback? onOpenWidgetStudio,
  VoidCallback? onOpenClockAlbum,
  VoidCallback? onOpenWaxEnvelopeUnseal,
  VoidCallback? onOpenCoupleSpaceHub,
  VoidCallback? onOpenCoupleSyncCenter,
  VoidCallback? onOpenCoupleActivityFeed,
}) {
  V3HapticsBridge.trigger('light_tap');
  final ValueNotifier<bool> canDismissNotifier = ValueNotifier<bool>(true);
  return showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    sheetKey: const Key('gallery_settings_modal_sheet'),
    title: '画廊设置与离线换机',
    showCloseButton: true,
    dismissibleListenable: canDismissNotifier,
    contentPadding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
    maxHeightFactor: 0.88,
    presentation: GallerySheetPresentation.auto,
    showFloatingClose: false,
    themeListenable: libraryStore,
    themeResolver: () => AdaptivePhotoTheme.fromGalleryTheme(
      themeId: libraryStore.effectiveGalleryTheme(),
      ambientTintEnabled: libraryStore.ambientTintEnabled,
    ),
    builder: (sheetCtx) {
      return _GallerySettingsSheetContent(
        hostContext: context,
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        theme: theme,
        canDismissNotifier: canDismissNotifier,
        onRestored: onRestored,
        backupService: backupService ?? BackupArchiveService.instance,
        vaultStore: vaultStore,
        ritualsStore: ritualsStore,
        coupleSpaceStore: coupleSpaceStore,
        coupleLibraryBridge: coupleLibraryBridge,
        mediaService: mediaService ?? MediaImportService.instance,
        onOpenTrashBin: onOpenTrashBin,
        onOpenVault: onOpenVault,
        onOpenWidgetStudio: onOpenWidgetStudio,
        onOpenClockAlbum: onOpenClockAlbum,
        onOpenWaxEnvelopeUnseal: onOpenWaxEnvelopeUnseal,
        onOpenCoupleSpaceHub: onOpenCoupleSpaceHub,
        onOpenCoupleSyncCenter: onOpenCoupleSyncCenter,
        onOpenCoupleActivityFeed: onOpenCoupleActivityFeed,
      );
    },
  ).whenComplete(canDismissNotifier.dispose);
}

class _GallerySettingsSheetContent extends StatefulWidget {
  const _GallerySettingsSheetContent({
    required this.hostContext,
    required this.libraryStore,
    required this.interactionStore,
    required this.theme,
    required this.backupService,
    required this.mediaService,
    this.canDismissNotifier,
    this.onRestored,
    this.vaultStore,
    this.ritualsStore,
    this.coupleSpaceStore,
    this.coupleLibraryBridge,
    this.onOpenTrashBin,
    this.onOpenVault,
    this.onOpenWidgetStudio,
    this.onOpenClockAlbum,
    this.onOpenWaxEnvelopeUnseal,
    this.onOpenCoupleSpaceHub,
    this.onOpenCoupleSyncCenter,
    this.onOpenCoupleActivityFeed,
  });

  final BuildContext hostContext;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final AdaptivePhotoTheme theme;
  final BackupArchiveService backupService;
  final MediaImportService mediaService;
  final ValueNotifier<bool>? canDismissNotifier;
  final VoidCallback? onRestored;
  final VaultStore? vaultStore;
  final RitualsStore? ritualsStore;
  final CoupleSpaceStore? coupleSpaceStore;
  final CoupleLibraryBridge? coupleLibraryBridge;
  final VoidCallback? onOpenTrashBin;
  final VoidCallback? onOpenVault;
  final VoidCallback? onOpenWidgetStudio;
  final VoidCallback? onOpenClockAlbum;
  final VoidCallback? onOpenWaxEnvelopeUnseal;
  final VoidCallback? onOpenCoupleSpaceHub;
  final VoidCallback? onOpenCoupleSyncCenter;
  final VoidCallback? onOpenCoupleActivityFeed;

  @override
  State<_GallerySettingsSheetContent> createState() =>
      _GallerySettingsSheetContentState();
}

class _GallerySettingsSheetContentState
    extends State<_GallerySettingsSheetContent> {
  StreamSubscription<BackupProgress>? _progressSub;
  BackupProgress? _progress;
  final _migrationProgress = ValueNotifier<BackupProgress?>(null);
  final _migrationLease = MigrationScreenLease();
  bool _migrating = false;
  String? _activePhaseLabel;
  bool _busy = false;
  bool _encryptExport = false;
  bool _includeVaultInExport = false;
  bool _auditingStorage = false;
  bool _storageDetailsExpanded = false;
  bool _advancedMaintenanceExpanded = false;
  StorageHealthReport? _lastAuditReport;
  int _versionTapCount = 0;
  DateTime? _lastVersionTapAt;
  bool _copyingDiagnostics = false;
  bool _popped = false;
  String? _pendingImportReviewId;
  int _reviewQueryEpoch = 0;
  VaultStore? _cachedVaultStore;
  Listenable? _mergedListenable;
  String _activeAnchorId = 'experience';
  final GlobalKey _experienceSectionKey = GlobalKey();
  final GlobalKey _backupSectionKey = GlobalKey();
  final GlobalKey _privacySectionKey = GlobalKey();
  final GlobalKey _storageSectionKey = GlobalKey();

  void _scrollToSection(String anchorId) {
    if (!mounted) return;
    setState(() => _activeAnchorId = anchorId);
    final GlobalKey targetKey = switch (anchorId) {
      'experience' => _experienceSectionKey,
      'backup' => _backupSectionKey,
      'privacy' => _privacySectionKey,
      'storage' => _storageSectionKey,
      _ => _experienceSectionKey,
    };
    final BuildContext? ctx = targetKey.currentContext;
    if (ctx == null) return;
    unawaited(
      Scrollable.ensureVisible(
        ctx,
        duration: AppMotion.reduceMotionOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        alignment: 0.04,
      ),
    );
  }

  void _syncDismissible() {
    widget.canDismissNotifier?.value = !_busy;
  }

  void _rebuildMergedListenable(VaultStore? vaultStore) {
    final visionService = OfflineVisionService.instance;
    _cachedVaultStore = vaultStore;
    _mergedListenable = Listenable.merge(<Listenable>[
      widget.libraryStore,
      widget.interactionStore,
      MotionPlaybackPreferences.instance,
      visionService.enabledNotifier,
      visionService.progressNotifier,
      visionService.isRunningNotifier,
      ?vaultStore,
      ?widget.coupleSpaceStore,
    ]);
  }

  @override
  void initState() {
    super.initState();
    GuestShowcaseLockController.instance.addListener(_onGuestReviewLockChanged);
    unawaited(_refreshPendingImportReview());
  }

  void _onGuestReviewLockChanged() {
    _reviewQueryEpoch++;
    if (!mounted) return;
    setState(() => _pendingImportReviewId = null);
    if (!GuestShowcaseLockController.instance.locked) {
      unawaited(_refreshPendingImportReview());
    }
  }

  Future<void> _refreshPendingImportReview() async {
    final epoch = ++_reviewQueryEpoch;
    if (GuestShowcaseLockController.instance.locked) return;
    final id = await widget.backupService.getPendingImportReview();
    if (!mounted || epoch != _reviewQueryEpoch ||
        GuestShowcaseLockController.instance.locked) {
      return;
    }
    setState(() => _pendingImportReviewId = id);
  }

  Future<void> _handlePendingImportReview() async {
    final reviewId = _pendingImportReviewId;
    if (_busy || reviewId == null || GuestShowcaseLockController.instance.locked) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AnimatedBuilder(
        animation: GuestShowcaseLockController.instance,
        builder: (context, child) {
          if (GuestShowcaseLockController.instance.locked) {
            final route = ModalRoute.of(dialogContext);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (dialogContext.mounted && route?.isActive == true) {
                Navigator.of(dialogContext).removeRoute(route!);
              }
            });
            return const SizedBox.shrink();
          }
          return GalleryActionDialog(
            key: const Key('pending_import_review_dialog'),
            title: const Text('保留待核实的导入记录？'),
            content: const Text('所有待核实的导入记录都会保留，其中可能包含旧图库的记录。确认后可继续导入，请在导入报告和待整理中自行核对。'),
            theme: _liveTheme,
            actions: GalleryModalActionRow(
              theme: _liveTheme,
              primaryKey: const Key('pending_import_review_confirm'),
              primaryLabel: '保留并继续',
              secondaryLabel: '取消',
              onPrimary: () => Navigator.pop(dialogContext, true),
              onSecondary: () => Navigator.pop(dialogContext, false),
            ),
          );
        },
      ),
    );
    if (!mounted || confirmed != true || GuestShowcaseLockController.instance.locked ||
        _pendingImportReviewId != reviewId) {
      return;
    }
    setState(() => _busy = true);
    _syncDismissible();
    try {
      final resolved = await widget.backupService.resolvePendingImportReview(reviewId);
      if (!mounted) return;
      if (!resolved) {
        _showToast('暂时无法完成核实，请稍后重试', icon: Icons.warning_amber_rounded);
        await _refreshPendingImportReview();
        return;
      }
      await ImportReportHistoryStore.instance.load();
      await _refreshPendingImportReview();
      if (mounted && !GuestShowcaseLockController.instance.locked) {
        _showToast('记录已保留，请在导入报告中核对', icon: Icons.check_circle_outline_rounded);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _syncDismissible();
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    unawaited(MotionPlaybackPreferences.instance.load());
    final resolvedVault = _resolveVaultStore(listen: true);
    if (_mergedListenable == null || !identical(resolvedVault, _cachedVaultStore)) {
      _rebuildMergedListenable(resolvedVault);
    }
  }

  @override
  void didUpdateWidget(covariant _GallerySettingsSheetContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.libraryStore, widget.libraryStore) ||
        !identical(oldWidget.interactionStore, widget.interactionStore) ||
        !identical(oldWidget.vaultStore, widget.vaultStore) ||
        !identical(oldWidget.coupleSpaceStore, widget.coupleSpaceStore)) {
      _rebuildMergedListenable(_resolveVaultStore(listen: true));
    }
  }

  Future<Set<String>> _collectAllReferencedMediaPaths() async {
    final activePaths = <String>{};
    final rituals = widget.ritualsStore;
    if (rituals != null) {
      if (!rituals.isLoaded) {
        try {
          await rituals.load();
        } catch (_) {}
      }
      activePaths.addAll(rituals.collectAllReferencedMediaPaths());
    }
    activePaths.addAll(widget.libraryStore.collectAllActiveMediaPaths());
    return activePaths;
  }

  VaultStore? _resolveVaultStore({bool listen = true}) {
    if (widget.vaultStore != null) return widget.vaultStore;
    if (listen) {
      return VaultScope.maybeOf(context) ??
          (widget.hostContext.mounted
              ? VaultScope.readMaybeOf(widget.hostContext)
              : null);
    }
    return VaultScope.readMaybeOf(context) ??
        (widget.hostContext.mounted
            ? VaultScope.readMaybeOf(widget.hostContext)
            : null);
  }

  @override
  void dispose() {
    _reviewQueryEpoch++;
    GuestShowcaseLockController.instance.removeListener(_onGuestReviewLockChanged);
    _cancelProgressSubscription();
    if (_migrating) unawaited(widget.backupService.cancelLanMigration());
    unawaited(_migrationLease.release());
    _migrationProgress.dispose();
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

  AdaptivePhotoTheme get _liveTheme => AdaptivePhotoTheme.fromGalleryTheme(
    themeId: widget.libraryStore.effectiveGalleryTheme(),
    ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
  );

  void _showToast(String message, {IconData? icon}) {
    final targetContext = widget.hostContext.mounted
        ? widget.hostContext
        : (mounted ? context : null);
    if (targetContext == null) return;
    GlassToast.show(
      targetContext,
      message,
      theme: _liveTheme,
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
      _syncDismissible();
    }
    _progressSub = widget.backupService.watchProgress().listen((event) {
      if (!mounted || !_busy) return;
      if (event.phase == phase || event.phase.isEmpty) {
        setState(() {
          _progress = event;
          if (_migrating) _migrationProgress.value = event;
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
        _syncDismissible();
      }
    }
  }

  Future<({bool confirmed, String? passphrase, bool includeVault})?>
  _showBackupExportDialog({
    required VaultStore? exportVault,
  }) {
    return showDialog<({bool confirmed, String? passphrase, bool includeVault})>(
      context: context,
      builder: (dCtx) => _BackupExportDialog(
        theme: _liveTheme,
        exportVault: exportVault,
        initialEncrypt: _encryptExport,
        initialIncludeVault: _includeVaultInExport && exportVault != null,
      ),
    );
  }

  Future<void> _handleExportBackup() async {
    if (_busy) return;
    V3HapticsBridge.trigger('light_tap');

    final vaultStore = _resolveVaultStore(listen: false);
    final epoch = vaultStore?.sessionEpoch;
    bool canExportVault() =>
        mounted &&
        vaultStore != null &&
        identical(_resolveVaultStore(listen: false), vaultStore) &&
        vaultStore.isInitialized &&
        vaultStore.isPrimaryMode &&
        vaultStore.sessionEpoch == epoch;
    final decision = await _showBackupExportDialog(
      exportVault: canExportVault() ? vaultStore : null,
    );
    if (decision == null || !decision.confirmed || !mounted) return;

    final includeVault = decision.includeVault;
    if (includeVault && !canExportVault()) return;
    final passphrase = decision.passphrase;
    final needPassphrase = passphrase != null && passphrase.isNotEmpty;
    if (mounted) {
      setState(() {
        _encryptExport = needPassphrase;
        _includeVaultInExport = includeVault;
      });
    }

    late final BackupExportResult res;
    try {
      res = await _runWithBackupProgress<BackupExportResult>(
        phase: 'export',
        label: needPassphrase ? '正在加密导出整库备份…' : '正在导出整库备份…',
        action: () async {
          await widget.libraryStore.flushChanges();
          await widget.interactionStore.flushForBackupOrThrow();
          await widget.ritualsStore?.flushChanges();
          if (includeVault && !canExportVault()) {
            return const BackupExportResult(status: BackupOpStatus.cancelled);
          }
          return widget.backupService.exportBackup(
            passphrase: passphrase,
            includeVault: includeVault,
          );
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
      final vaultSuffix = res.hasVault
          ? ' · 含暗室 ${res.vaultItemCount} 项'
          : '';
      final encryptSuffix = res.isEncrypted ? ' · 已口令加密' : '';
      final integritySuffix = res.integrityVerified
          ? ' · 完整性校验通过'
          : ' · 保存位置不支持完整性校验';
      _showToast(
        '已导出 ${res.albumCount} 本相册 · ${res.photoCount} 张照片（含 ${res.motionPhotoCount} 张动态）$audioSuffix$vaultSuffix$encryptSuffix$integritySuffix',
        icon: Icons.check_circle_outline_rounded,
      );
      return;
    }
    _showToast(
      BackupArchiveService.describeError(res.errorCode),
      icon: Icons.error_outline_rounded,
    );
  }

  Future<({BackupInspectResult info, String passphrase})?>
  _showUnlockEncryptedBackupDialog({
    required BackupInspectResult initialInfo,
  }) {
    final targetId = initialInfo.sessionId ?? initialInfo.uri ?? '';
    return showDialog<({BackupInspectResult info, String passphrase})>(
      context: context,
      barrierDismissible: false,
      builder: (dCtx) => _UnlockBackupPassphraseDialog(
        theme: _liveTheme,
        backupService: widget.backupService,
        targetId: targetId,
      ),
    );
  }

  Future<void> _handleRestoreBackup() async {
    if (_busy) return;
    V3HapticsBridge.trigger('light_tap');

    var info = await _runWithBackupProgress<BackupInspectResult>(
      phase: 'inspect',
      label: '正在校验备份包…',
      action: widget.backupService.inspectBackup,
    );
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

    var sessionId = info.sessionId!;
    String? unlockedPassphrase;
    if (info.isEncrypted && info.requiresPassphrase) {
      final unlockOutcome = await _showUnlockEncryptedBackupDialog(
        initialInfo: info,
      );
      if (unlockOutcome == null || !mounted) {
        await widget.backupService.cancelRestore(sessionId);
        return;
      }
      info = unlockOutcome.info;
      unlockedPassphrase = unlockOutcome.passphrase;
      sessionId = info.sessionId ?? sessionId;
    }

    final vaultStore = _resolveVaultStore(listen: false);
    final previewDecision = await _showRestorePreviewDialog(
      info,
      localHasVault: info.localHasVault || (vaultStore?.isInitialized == true),
    );
    if (previewDecision == null || !previewDecision.confirmed) {
      await widget.backupService.cancelRestore(sessionId);
      return;
    }
    if (!mounted) {
      await widget.backupService.cancelRestore(sessionId);
      return;
    }

    await _restoreGallery(
      action: () => widget.backupService.commitRestore(
        sessionId,
        passphrase: unlockedPassphrase,
        replaceLocalVault: previewDecision.replaceLocalVault,
      ),
      onFreezeFailure: () => widget.backupService.cancelRestore(sessionId),
      successMessage: '已恢复 ${info.albumCount} 本相册 · ${info.photoCount} 张照片（含 ${info.motionPhotoCount} 张动态）'
          '${info.customAudioCount > 0 ? ' · 含 ${info.customAudioCount} 首专属配乐' : ''}',
    );
  }

  Future<void> _handleLanMigrationSend() async {
    if (_busy) return;
    final couple = widget.coupleSpaceStore;
    if (couple != null && (!couple.isLoaded || couple.loadFailed)) {
      _showToast('双人历史尚未完整读取，请稍后重试换机', icon: Icons.error_outline_rounded);
      return;
    }
    final service = widget.backupService;
    try {
      await _runWithBackupProgress<void>(
        phase: 'export',
        label: '正在准备面对面换机…',
        action: () async {
          await widget.libraryStore.flushChanges();
          await widget.interactionStore.flushForBackupOrThrow();
          await widget.ritualsStore?.flushChanges();
          if (!mounted) return;
          final bridge = widget.coupleLibraryBridge;
          Future<MigrationPreflight> inspect() {
            final history = _migrationExchangeHistory();
            return bridge?.inspectMissingPartnerOriginalsForMigration(service, history) ??
                service.preflightLanMigration(exchangeHistoryJson: history);
          }
          final snapshot = await inspect();
          if (!mounted) return;
          final reserve = bridge != null && (snapshot.missing.isNotEmpty || snapshot.available.isNotEmpty);
          try {
            if (reserve) {
              await bridge.pinMigrationOriginals([...snapshot.available, ...snapshot.missing]);
              if (!mounted) return;
            }
            final ready = await showDialog<bool>(
              context: context,
              barrierDismissible: false,
              builder: (_) => LanMigrationPreflightDialog(
                theme: _liveTheme, initial: snapshot, inspect: inspect,
                fetch: (keys, progress, cancelled) async {
                  await bridge?.prefetchMissingPartnerOriginals(keys, progress, cancelled);
                },
              ),
            );
            if (!mounted || ready != true) return;
            _migrationProgress.value = null;
            _migrating = true;
            try {
              await _migrationLease.run(() async {
                final reply = await service.startLanMigration(exchangeHistoryJson: _migrationExchangeHistory());
                final invitation = reply.invitation;
                if (invitation == null) {
                  _showToast(BackupArchiveService.describeError(reply.errorCode), icon: Icons.error_outline_rounded);
                  return;
                }
                try {
                  if (!mounted) return;
                  await showDialog<void>(
                    context: context,
                    barrierDismissible: false,
                    builder: (dialogContext) => _LanMigrationCodeDialog(
                      invitation: invitation,
                      progress: _migrationProgress,
                      lease: _migrationLease,
                      service: service,
                      theme: _liveTheme,
                    ),
                  );
                } finally {
                  await _migrationLease.release();
                  await service.cancelLanMigration();
                }
              });
            } finally {
              _migrating = false;
            }
          } finally {
            if (reserve) await bridge.pinMigrationOriginals(const []);
          }
        },
      );
    } on PlatformException catch (error) {
      if (mounted) {
        _showToast(BackupArchiveService.describeError(error.code), icon: Icons.error_outline_rounded);
      }
    } catch (_) {
      if (mounted) _showToast('换机码暂时无法生成，请检查 Wi-Fi 或热点', icon: Icons.error_outline_rounded);
    }
  }

  String? _migrationExchangeHistory() {
    final engine = widget.coupleSpaceStore?.mergeEngine;
    if (engine == null) return null;
    final photoIds = <String, String>{};
    for (final entry in widget.libraryStore.orderedPhotoEntries) {
      photoIds[engine.resolveCanonicalPhotoId(entry.photo.id)] = entry.photo.id;
    }
    for (final item in widget.libraryStore.trashItems) {
      for (final photo in item.allPhotos) {
        photoIds.putIfAbsent(engine.resolveCanonicalPhotoId(photo.id), () => photo.id);
      }
    }
    final entries = <Map<String, dynamic>>[];
    for (final diary in engine.allDiaryEntries) {
      final id = photoIds[engine.resolveCanonicalPhotoId(diary.photoId)];
      if (id == null) continue;
      entries.add(diary.toJson()..['photoId'] = id);
    }
    return entries.isEmpty ? null : jsonEncode({'entries': entries});
  }

  Future<void> _handleLanMigrationReceive() async {
    if (_busy) return;
    final invitation = await Navigator.of(context).push<String>(
      GalleryPageRoute<String>(
        builder: (_) => QrScannerPage(
          theme: _liveTheme,
          title: '扫描旧手机的换机码',
          hint: '先让两台手机连到同一个 Wi-Fi 或热点',
        ),
      ),
    );
    if (!mounted || invitation == null) return;
    if (!invitation.startsWith('wym1:')) {
      _showToast('请扫描旧手机设置页的换机码', icon: Icons.error_outline_rounded);
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => GalleryActionDialog(
        title: const Text('接收旧手机图库？'),
        content: const Text(
          '校验通过后，旧机的图库和暗室将替换新机数据。交换日记与历史留声可在照片背面查看和连播。双人绑定需要在新机重新建立，暗室仍使用旧机密码。',
        ),
        theme: _liveTheme,
        actions: GalleryModalActionRow(
          theme: _liveTheme,
          primaryLabel: '开始接收',
          secondaryLabel: '取消',
          onPrimary: () => Navigator.pop(dialogContext, true),
          onSecondary: () => Navigator.pop(dialogContext, false),
        ),
      ),
    );
    if (!mounted || confirmed != true) return;
    await _restoreGallery(
      action: () async {
        if (!mounted) return const BackupRestoreResult(status: BackupOpStatus.cancelled);
        final nav = Navigator.of(context, rootNavigator: true);
        _migrationProgress.value = null;
        _migrating = true;
        final route = DialogRoute<void>(
          context: context, barrierDismissible: false,
          builder: (_) => PopScope(
            canPop: false,
            child: GalleryActionDialog(
              theme: _liveTheme, title: const Text('正在接收旧手机图库'),
              content: _MigrationMeter(progress: _migrationProgress),
              actions: GalleryModalActionRow(theme: _liveTheme, primaryLabel: '取消接收',
                onPrimary: () async {
                  await _migrationLease.release();
                  await widget.backupService.cancelLanMigration();
                },
              ),
            ),
          ),
        );
        unawaited(nav.push(route));
        try {
          return await _migrationLease.run(() => widget.backupService.receiveLanMigration(invitation));
        } finally {
          _migrating = false;
          if (route.isActive) nav.removeRoute(route);
        }
      },
      progressLabel: '正在接收并逐项校验旧手机的图库…',
      successMessage: '换机完成，已校验并恢复旧手机图库',
    );
  }

  Future<void> _restoreGallery({
    required Future<BackupRestoreResult> Function() action,
    Future<Object?> Function()? onFreezeFailure,
    String progressLabel = '正在原子恢复画廊…',
    required String successMessage,
  }) async {
    final coordinator = BackgroundImportCoordinator.instance;
    if (!coordinator.tryBeginLibraryRestore()) {
      await onFreezeFailure?.call();
      _showToast('正在导入照片或恢复图库，请稍后再试', icon: Icons.info_outline);
      return;
    }
    try {
      await _restoreWhileImportsPaused(
        action: action,
        onFreezeFailure: onFreezeFailure,
        progressLabel: progressLabel,
        successMessage: successMessage,
      );
    } finally {
      coordinator.endLibraryRestore();
    }
  }

  Future<void> _restoreWhileImportsPaused({
    required Future<BackupRestoreResult> Function() action,
    required Future<Object?> Function()? onFreezeFailure,
    required String progressLabel,
    required String successMessage,
  }) async {
    final vaultStore = _resolveVaultStore(listen: false);
    // 项 2（排他冻结强校验）：先中止在途留声录音/播放，再依次冻结三套 Store（含 RitualsStore）；
    // 任一冻结失败即刻中止恢复，finally 严格逆序释放本次已成功获得的冻结，待原生冻结完全释放后再并发热重载。
    final voiceService = VoiceNoteService.instance;
    final hasActiveRecording =
        voiceService.recordStateNotifier.value.isRecording ||
        voiceService.recordStateNotifier.value.activeTargetKey != null;
    final hasActivePlayback =
        voiceService.playbackStateNotifier.value.isPlaying ||
        voiceService.playbackStateNotifier.value.playingFileName != null;
    if (hasActiveRecording) {
      try {
        await voiceService.cancelRecording().timeout(
          const Duration(milliseconds: 250),
        );
      } catch (_) {}
    } else {
      unawaited(voiceService.cancelRecording().catchError((Object _) {}));
    }
    if (hasActivePlayback) {
      try {
        await voiceService.stopPlayback().timeout(
          const Duration(milliseconds: 250),
        );
      } catch (_) {}
    } else {
      unawaited(voiceService.stopPlayback().catchError((Object _) {}));
    }

    BackupRestoreResult? restoreRes;
    String? freezeFailureMessage;
    final coupleStore = widget.coupleSpaceStore;
    var coupleFrozen = false;
    var libraryFrozen = false;
    var interactionFrozen = false;
    var ritualsFrozen = false;
    try {
      try {
        if (coupleStore != null) {
          await coupleStore.beginExclusiveStorageFreeze();
          coupleFrozen = true;
          try {
            await coupleStore.disconnectTransport(disposeTransport: true);
          } catch (_) {}
        }
        await widget.libraryStore.beginExclusiveStorageFreeze();
        libraryFrozen = true;
        await widget.interactionStore.beginExclusiveStorageFreeze();
        interactionFrozen = true;
        if (widget.ritualsStore != null) {
          await widget.ritualsStore!.enterStorageFreeze();
          ritualsFrozen = true;
        }
      } on StorageFreezeException catch (error) {
        final msg = error.message.trim();
        freezeFailureMessage = msg.isNotEmpty ? msg : '存储正忙，稍后重试';
      } on PlatformException catch (error) {
        freezeFailureMessage = DiagnosticLogService.describeStructuredError(
          error.code,
        );
      } catch (_) {
        freezeFailureMessage = '存储正忙，稍后重试';
      }

      if (freezeFailureMessage == null) {
        restoreRes = await _runWithBackupProgress<BackupRestoreResult>(
          phase: 'restore',
          label: progressLabel,
          action: action,
        );
      }
    } finally {
      try {
        if (ritualsFrozen) {
          widget.ritualsStore?.exitStorageFreeze();
        }
      } finally {
        try {
          if (interactionFrozen) {
            await widget.interactionStore.endExclusiveStorageFreeze();
          }
        } finally {
          try {
            if (libraryFrozen) {
              await widget.libraryStore.endExclusiveStorageFreeze();
            }
          } finally {
            if (coupleFrozen) {
              coupleStore?.endExclusiveStorageFreeze();
            }
          }
        }
      }
    }

    if (freezeFailureMessage != null) {
      await onFreezeFailure?.call();
      _showToast(
        freezeFailureMessage,
        icon: Icons.error_outline_rounded,
      );
      return;
    }

    if (restoreRes == null || restoreRes.status == BackupOpStatus.cancelled) {
      return;
    }
    if (restoreRes.status != BackupOpStatus.success) {
      final code = restoreRes.errorCode;
      final pendingMessage = restoreRes.pendingCleanupMessage;
      if (restoreRes.verificationRequired) {
        await _refreshPendingImportReview();
      }
      if (restoreRes.rollbackIncomplete ||
          code == 'rollback_incomplete' ||
          code == 'rollback_failed') {
        _showToast(
          '恢复中断，原图库恢复尚未完成，请重启应用以继续自动修复原数据',
          icon: Icons.warning_amber_rounded,
        );
      } else if (pendingMessage != null) {
        _showToast(pendingMessage, icon: Icons.warning_amber_rounded);
      } else {
        _showToast(
          BackupArchiveService.describeError(code),
          icon: Icons.error_outline_rounded,
        );
      }
      return;
    }

    BackgroundImportCoordinator.instance.resetForLibraryRestore();
    widget.libraryStore.clearPendingImportFiles();
    PhotoImageProviders.clearProviderCache(clearImageCache: true);
    try {
      await ImportReportHistoryStore.instance.resetForLibraryRestore();
      await Future.wait<void>(<Future<void>>[
        widget.libraryStore.reloadFromDisk(),
        widget.interactionStore.reloadFromDisk(),
        if (widget.ritualsStore != null) widget.ritualsStore!.reloadFromDisk(),
        if (coupleStore != null)
          coupleStore.resetForBackupRestore().then<void>((_) {}),
      ]);
      if (widget.ritualsStore != null) {
        unawaited(
          widget.ritualsStore!
              .syncFromLibrary(widget.libraryStore)
              .catchError((Object _) {}),
        );
      }
      if (vaultStore != null) {
        await vaultStore.refreshStatus();
      }
      unawaited(
        OfflineVisionService.instance
            .syncSearchIndex(
              widget.libraryStore,
              widget.interactionStore,
              rebuildAll: true,
            )
            .catchError((Object _) => (ok: false, indexedCount: 0, engine: 'plain')),
      );
    } catch (_) {
      _showToast(
        '备份已写入，重新载入画廊时遇到异常，请重启应用查看',
        icon: Icons.warning_amber_rounded,
      );
      return;
    }

    if (restoreRes.verificationRequired) {
      await _refreshPendingImportReview();
    }
    widget.onRestored?.call();
    V3HapticsBridge.trigger('heart_bloom');
    if (mounted && ModalRoute.of(context)?.isCurrent == true && !_popped) {
      _popped = true;
      Navigator.of(context).pop();
    }
    _showToast(
      restoreRes.pendingCleanupMessage ?? successMessage,
      icon: restoreRes.cleanupPending
          ? Icons.warning_amber_rounded
          : Icons.check_circle_outline_rounded,
    );
  }

  Widget _buildFallbackCouplePhoto(
    BuildContext ctx,
    String photoId,
    AdaptivePhotoTheme theme, {
    required PhotoDecodeTier tier,
    double? logicalWidth,
  }) {
    PhotoItem? found;
    for (final entry in widget.libraryStore.allPhotoEntries()) {
      if (entry.photo.id == photoId) {
        found = entry.photo;
        break;
      }
    }
    if (found == null || found.assetPath.trim().isEmpty) {
      return Container(
        color: theme.surfaceSecondary,
        alignment: Alignment.center,
        child: Icon(
          Icons.photo_outlined,
          size: 18,
          color: theme.textSecondary.withValues(alpha: 0.65),
        ),
      );
    }
    final double dpr = MediaQuery.devicePixelRatioOf(ctx);
    final double logicalW = logicalWidth ?? MediaQuery.sizeOf(ctx).width;
    return Image(
      image: PhotoImageProviders.stillForTier(
        found.assetPath,
        tier: tier,
        logicalScreenWidth: logicalW,
        devicePixelRatio: dpr,
        isAnimated: found.isAnimatedImage,
        sha256: found.sha256,
      ),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (context, error, stackTrace) => Container(
        color: theme.surfaceSecondary,
        alignment: Alignment.center,
        child: Icon(
          Icons.broken_image_outlined,
          size: 18,
          color: theme.textSecondary.withValues(alpha: 0.65),
        ),
      ),
    );
  }

  CoupleCoManageCenterPage _buildFallbackCoManagePage(
    CoupleSpaceStore store,
    AdaptivePhotoTheme theme, {
    required CoupleCoManageTab initialTab,
  }) {
    final albums = widget.libraryStore.albums;
    final AlbumModel? primaryAlbum = albums.isNotEmpty ? albums.first : null;
    final List<String>? candidateIds = primaryAlbum?.photos
        .map((p) => p.id)
        .toList(growable: false);
    return CoupleCoManageCenterPage(
      store: store,
      theme: theme,
      initialTab: initialTab,
      albumId: primaryAlbum?.albumId ?? 'album_default',
      albumTitle: primaryAlbum?.title ?? '双人默契挑图',
      candidatePhotoIds: candidateIds,
      photoThumbnailBuilder: (ctx, photoId) => _buildFallbackCouplePhoto(
        ctx,
        photoId,
        theme,
        tier: PhotoDecodeTier.microGrid,
        logicalWidth: 84.0,
      ),
      photoPreviewBuilder: (ctx, photoId) => _buildFallbackCouplePhoto(
        ctx,
        photoId,
        theme,
        tier: PhotoDecodeTier.editorialCard,
      ),
    );
  }

  Future<void> _handleOpenCouplePage({
    required VoidCallback? callback,
    required Widget Function(CoupleSpaceStore store, AdaptivePhotoTheme theme)
    pageBuilder,
  }) async {
    if (_busy || _popped || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    V3HapticsBridge.trigger('light_tap');
    final navigator = Navigator.of(context);
    final theme = _liveTheme;
    _popped = true;
    navigator.pop();
    if (callback != null) {
      callback();
      return;
    }
    final externalStore = widget.coupleSpaceStore;
    final store = externalStore ?? CoupleSpaceStore();
    if (externalStore == null) {
      unawaited(store.load().catchError((Object _) => false));
    }
    final routeFuture = navigator.push<void>(
      GalleryPageRoute<void>(
        builder: (_) => pageBuilder(store, theme),
      ),
    );
    if (externalStore == null) {
      unawaited(
        routeFuture.whenComplete(() {
          // 等待退场动画帧完全结束再释放兜底 Store，杜绝退场首帧 used-after-dispose 崩溃
          unawaited(
            Future<void>.delayed(
              const Duration(milliseconds: 500),
              store.dispose,
            ),
          );
        }),
      );
    } else {
      unawaited(routeFuture);
    }
  }

  Future<void> _handleOpenCoupleCoManageCenter() => _handleOpenCouplePage(
    callback: widget.onOpenCoupleSpaceHub,
    pageBuilder: (store, theme) => _buildFallbackCoManagePage(
      store,
      theme,
      initialTab: CoupleCoManageTab.space,
    ),
  );

  Future<void> _handleOpenCoupleSyncQuickEntry() => _handleOpenCouplePage(
    callback: widget.onOpenCoupleSyncCenter ?? widget.onOpenCoupleSpaceHub,
    pageBuilder: (store, theme) => _buildFallbackCoManagePage(
      store,
      theme,
      initialTab: CoupleCoManageTab.sync,
    ),
  );

  Future<void> _handleOpenCoupleActivityQuickEntry() => _handleOpenCouplePage(
    callback: widget.onOpenCoupleActivityFeed ?? widget.onOpenCoupleSpaceHub,
    pageBuilder: (store, theme) => _buildFallbackCoManagePage(
      store,
      theme,
      initialTab: CoupleCoManageTab.activity,
    ),
  );

  Future<void> _handleOpenTrashBin() async {
    if (_busy || _popped || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    V3HapticsBridge.trigger('light_tap');
    final navigator = Navigator.of(context);
    _popped = true;
    navigator.pop();
    if (widget.onOpenTrashBin != null) {
      widget.onOpenTrashBin!();
      return;
    }
    unawaited(
      navigator.push<void>(
        GalleryPageRoute<void>(
          builder: (_) => TrashBinPage(
            libraryStore: widget.libraryStore,
            interactionStore: widget.interactionStore,
          ),
        ),
      ),
    );
  }

  Future<void> _handleOpenWaxEnvelopeUnseal() async {
    if (_busy || _popped || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    V3HapticsBridge.trigger('light_tap');
    final hostCtx = widget.hostContext;
    final navigator = Navigator.of(context);
    _popped = true;
    navigator.pop();
    if (widget.onOpenWaxEnvelopeUnseal != null) {
      widget.onOpenWaxEnvelopeUnseal!();
      return;
    }
    if (!hostCtx.mounted) return;
    final provided = widget.ritualsStore;
    if (provided != null) {
      await openWaxEnvelopeUnsealPage(
        hostCtx,
        theme: _liveTheme,
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
        ritualsStore: provided,
        vaultStore: widget.vaultStore,
      );
      return;
    }
    final fallbackStore = RitualsStore();
    try {
      await fallbackStore.load().catchError((Object _) {});
      if (!hostCtx.mounted) return;
      await openWaxEnvelopeUnsealPage(
        hostCtx,
        theme: _liveTheme,
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
        ritualsStore: fallbackStore,
        vaultStore: widget.vaultStore,
      );
    } finally {
      unawaited(
        Future<void>.delayed(
          const Duration(milliseconds: 500),
          fallbackStore.dispose,
        ),
      );
    }
  }

  Future<void> _handleOpenWidgetStudio() async {
    if (_busy || _popped || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    V3HapticsBridge.trigger('light_tap');
    final hostCtx = widget.hostContext;
    final navigator = Navigator.of(context);
    _popped = true;
    navigator.pop();
    if (widget.onOpenWidgetStudio != null) {
      widget.onOpenWidgetStudio!();
      return;
    }
    if (!hostCtx.mounted) return;
    final provided = widget.ritualsStore;
    if (provided != null) {
      await showWidgetStudioSheet(
        hostCtx,
        couple: widget.coupleSpaceStore, interactions: widget.interactionStore,
        theme: _liveTheme,
        libraryStore: widget.libraryStore,
        ritualsStore: provided,
      );
      return;
    }
    final fallbackStore = RitualsStore();
    try {
      await fallbackStore.load().catchError((Object _) {});
      if (!hostCtx.mounted) return;
      await showWidgetStudioSheet(
        hostCtx,
        couple: widget.coupleSpaceStore, interactions: widget.interactionStore,
        theme: _liveTheme,
        libraryStore: widget.libraryStore,
        ritualsStore: fallbackStore,
      );
    } finally {
      // 等待底部弹窗退场动画帧完全结束再释放兜底 Store，杜绝 used-after-dispose
      unawaited(
        Future<void>.delayed(
          const Duration(milliseconds: 500),
          fallbackStore.dispose,
        ),
      );
    }
  }

  Future<void> _handleOpenClockAlbum() async {
    if (_busy || _popped || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final callback = widget.onOpenClockAlbum;
    if (callback == null) return;
    V3HapticsBridge.trigger('light_tap');
    final navigator = Navigator.of(context);
    _popped = true;
    navigator.pop();
    callback();
  }

  Future<void> _handleOpenVaultGate() async {
    if (_busy || _popped || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    V3HapticsBridge.trigger('light_tap');
    final vaultStore = _resolveVaultStore(listen: false);
    final navigator = Navigator.of(context);
    _popped = true;
    navigator.pop();
    if (widget.onOpenVault != null) {
      widget.onOpenVault!();
      return;
    }
    unawaited(
      navigator.push<void>(
        GalleryPageRoute<void>(
          builder: (_) => VaultGatePage(
            libraryStore: widget.libraryStore,
            interactionStore: widget.interactionStore,
            vaultStore: vaultStore,
          ),
        ),
      ),
    );
  }

  Future<void> _handleOpenStorageSlimSheet(
    StorageSlimFocusMode focusMode,
  ) async {
    if (_busy || _auditingStorage || _migrating || !mounted) return;
    V3HapticsBridge.trigger('light_tap');
    final rituals = widget.ritualsStore;
    if (rituals != null && !rituals.isLoaded) {
      try {
        await rituals.load();
      } catch (_) {}
    }
    final couple = widget.coupleSpaceStore;
    if (couple != null && !couple.isLoaded) {
      try {
        await couple.load();
      } catch (_) {}
    }
    if (!mounted) return;
    final bridge = widget.coupleLibraryBridge;
    final guard = widget.libraryStore.createUnifiedDuplicateReferenceGuard(
      ritualsStore: rituals,
      coupleSpaceStore: couple,
      isAlbumStarred: bridge?.isResident,
      isMigrationOrStarProtected: (path) {
        if (_migrating) return true;
        final norm = normalizeDuplicatePathKey(path);
        if (norm.isEmpty) return false;
        for (final album in widget.libraryStore.albums) {
          final albumStarred = bridge != null && bridge.isResident(album.albumId);
          for (final photo in album.photos) {
            final photoStarred =
                albumStarred || widget.interactionStore.isFavorite(photo.id);
            if (!photoStarred) continue;
            if (normalizeDuplicatePathKey(photo.assetPath) == norm) {
              return true;
            }
            final motion = photo.motionVideoPath;
            if (motion != null && normalizeDuplicatePathKey(motion) == norm) {
              return true;
            }
          }
        }
        return false;
      },
    );
    await showStorageSlimSheet(
      context: context,
      theme: _liveTheme,
      libraryStore: widget.libraryStore,
      interactionStore: widget.interactionStore,
      ritualsStore: rituals,
      coupleSpaceStore: couple,
      initialFocusMode: focusMode,
      commitLibraryRewrite: widget.libraryStore.applyDuplicatePhotoMergePlan,
      referenceGuard: guard,
      enablePhysicalDeletion: true,
    );
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _handleStorageHealthAudit() async {
    if (_busy || _auditingStorage) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() => _auditingStorage = true);
    StorageHealthReport report;
    try {
      final activePaths = await _collectAllReferencedMediaPaths();
      if (!mounted) return;
      report = await widget.mediaService.runStorageHealthAudit(
        activePaths: activePaths,
        dryRun: true,
      );
    } catch (_) {
      if (mounted) {
        setState(() => _auditingStorage = false);
      }
      _showToast('存储空间体检失败，请稍后重试', icon: Icons.error_outline_rounded);
      return;
    }
    if (!mounted) return;
    setState(() {
      _auditingStorage = false;
      _lastAuditReport = report;
    });

    final theme = _liveTheme;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final vaultStore = _resolveVaultStore(listen: false);
    final showVaultSize =
        vaultStore?.isUnlocked == true && !vaultStore!.isDecoyMode;
    var currentReport = report;
    var purging = false;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dCtx) {
        return StatefulBuilder(
          builder: (dCtx, setDialogState) {
            final canPurge =
                currentReport.orphanCount > 0 || currentReport.orphanBytes > 0;
            final visibleTotalBytes = showVaultSize
                ? currentReport.totalBytes
                : (currentReport.totalBytes - currentReport.vaultBytes)
                    .clamp(0, currentReport.totalBytes);
            final dialogSnapshot = LibraryMaintenanceHelper.buildFromHealthReport(
              StorageHealthReport(
                orphanCount: currentReport.orphanCount,
                orphanBytes: currentReport.orphanBytes,
                reclaimedBytes: currentReport.reclaimedBytes,
                photoCount: currentReport.photoCount,
                photoBytes: currentReport.photoBytes,
                motionBytes: currentReport.motionBytes,
                audioCount: currentReport.audioCount,
                audioBytes: currentReport.audioBytes,
                voiceNoteCount: currentReport.voiceNoteCount,
                voiceNoteBytes: currentReport.voiceNoteBytes,
                thumbCacheBytes:
                    currentReport.thumbCacheBytes +
                    currentReport.thumbPyramidBytes +
                    currentReport.syncBlobsBytes,
                thumbPyramidBytes: currentReport.thumbPyramidBytes,
                syncBlobsBytes: currentReport.syncBlobsBytes,
                vaultBytes: currentReport.vaultBytes,
              ),
              includeVault: showVaultSize,
              voiceNoteCount: currentReport.voiceNoteCount,
              voiceNoteBytes: currentReport.voiceNoteBytes,
            );
            final int totalThumbCacheBytes =
                currentReport.thumbCacheBytes + currentReport.thumbPyramidBytes;
            return PopScope(
              canPop: !purging,
              child: GalleryActionDialog(
                key: const Key('storage_audit_dialog'),
                theme: theme,
                insetPadding: _adaptiveSettingsDialogInsetPadding(dCtx),
                title: Text(
                  '存储占用与残留清理',
                  style: ThemeTypography.titleStyle(
                    color: theme.textPrimary,
                    fontSize: 17,
                    letterSpacing: theme.pack.titleLetterSpacing * 0.6,
                  ),
                ),
                content: DefaultTextStyle.merge(
                  style: TextStyle(fontFamily: Theme.of(dCtx).textTheme.bodyMedium?.fontFamily),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (currentReport.lowSpace)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Text(
                            '手机可用空间不足 500 MB，建议先清理残留文件，再同步或导出照片。',
                            style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                          ),
                        ),
                      _buildSegmentedStorageBar(
                        dialogSnapshot,
                        theme,
                        reduceMotion: reduceMotion,
                      ),
                      const SizedBox(height: 12),
                      _buildAuditRow(
                        label: '照片原图（${currentReport.photoCount} 张）',
                        value: _formatBytes(currentReport.photoBytes),
                        theme: theme,
                      ),
                      _buildAuditRow(
                        label: '实况伴生视频',
                        value: _formatBytes(currentReport.motionBytes),
                        theme: theme,
                      ),
                      _buildAuditRow(
                        label: '专属配乐（${currentReport.audioCount} 首）',
                        value: _formatBytes(currentReport.audioBytes),
                        theme: theme,
                      ),
                      if (currentReport.voiceNoteCount > 0 ||
                          currentReport.voiceNoteBytes > 0)
                        _buildAuditRow(
                          label: '明信片留声（${currentReport.voiceNoteCount} 段）',
                          value: _formatBytes(currentReport.voiceNoteBytes),
                          theme: theme,
                        ),
                      _buildAuditRow(
                        label: '缩略图磁盘缓存',
                        value: _formatBytes(totalThumbCacheBytes),
                        theme: theme,
                      ),
                      if (currentReport.syncBlobsBytes > 0)
                        _buildAuditRow(
                          label: '双人同步密文缓存',
                          value: _formatBytes(currentReport.syncBlobsBytes),
                          theme: theme,
                        ),
                      if (showVaultSize && currentReport.vaultBytes > 0)
                        _buildAuditRow(
                          label: '隐私暗室加密分舱',
                          value: _formatBytes(currentReport.vaultBytes),
                          theme: theme,
                        ),
                      Divider(height: 16, color: theme.dividerColor),
                      _buildAuditRow(
                        label: '画廊私有总占用',
                        value: _formatBytes(visibleTotalBytes),
                        theme: theme,
                        emphasize: true,
                      ),
                      const SizedBox(height: 10),
                      V124StorageCleanupPanel(
                        key: const Key('storage_audit_v124_categories_panel'),
                        theme: theme,
                        data: V124StorageCleanupViewData.fromStorageHealthReport(
                          currentReport,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          color: canPurge
                              ? theme.accent.withValues(
                                  alpha: theme.isLight ? 0.10 : 0.18,
                                )
                              : theme.cardSurfaceBg,
                          border: Border.all(
                            color: canPurge
                                ? theme.accent.withValues(alpha: 0.35)
                                : theme.cardBorderColor,
                            width: 0.7,
                          ),
                        ),
                        child: Text(
                          LibraryMaintenanceHelper.buildSelfHealAdvice(
                            currentReport,
                          ),
                          style: ThemeTypography.editorialCaptionStyle(
                            fontSize: 12,
                            height: 1.45,
                            color: theme.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                actions: GalleryModalActionRow(
                  theme: theme,
                  primaryLabel: canPurge
                      ? (purging ? '清理中…' : '一键清理残留文件')
                      : '关闭',
                  primaryKey: canPurge
                      ? const Key('storage_audit_purge_btn')
                      : null,
                  secondaryLabel: canPurge ? '关闭' : null,
                  onSecondary: purging
                      ? null
                      : () {
                          if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                          Navigator.of(dCtx).pop();
                        },
                  onPrimary: !canPurge
                      ? () => Navigator.of(dCtx).pop()
                      : purging
                      ? null
                      : () async {
                          if (purging || _busy) return;
                          setDialogState(() => purging = true);
                          if (mounted) {
                            setState(() {
                              _busy = true;
                              _activePhaseLabel = '正在清理残留文件…';
                              _progress = null;
                            });
                            _syncDismissible();
                          }
                          try {
                            late Set<String> latestActive;
                            final result =
                                await runLockedDuplicateMaintenanceAndOrphanPurge(
                                  libraryStore: widget.libraryStore,
                                  shouldContinue: () => mounted,
                                  collectActiveMediaPaths:
                                      _collectAllReferencedMediaPaths,
                                  purgeOrphanMedia: (paths) {
                                    latestActive = paths;
                                    return widget.mediaService.purgeOrphanMedia(
                                      paths,
                                      dryRun: false,
                                    );
                                  },
                                );
                            final purgedReport = result.report;
                            if (purgedReport == null) {
                              throw StateError('Maintenance cancelled');
                            }
                            final refreshedReport = await widget.mediaService
                                .runStorageHealthAudit(
                                  activePaths: latestActive,
                                  dryRun: true,
                                );
                            if (mounted) {
                              setState(() {
                                _lastAuditReport = refreshedReport;
                              });
                            }
                            if (dCtx.mounted) {
                              setDialogState(() {
                                currentReport = refreshedReport;
                                purging = false;
                              });
                            }
                            V3HapticsBridge.trigger('heart_bloom');
                            _showToast(
                              '已清理残留文件，释放 ${_formatBytes(purgedReport.reclaimedBytes)}',
                              icon: Icons.cleaning_services_outlined,
                            );
                          } catch (_) {
                            if (dCtx.mounted) {
                              setDialogState(() => purging = false);
                            }
                            _showToast(
                              '清理残留文件失败，请稍后重试',
                              icon: Icons.error_outline_rounded,
                            );
                          } finally {
                            if (mounted) {
                              setState(() {
                                _busy = false;
                                _activePhaseLabel = null;
                                _progress = null;
                              });
                              _syncDismissible();
                            }
                          }
                        },
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildAuditRow({
    required String label,
    required String value,
    required AdaptivePhotoTheme theme,
    bool emphasize = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.bodyStyle.copyWith(
                fontSize: emphasize ? 13.5 : 12.8,
                fontWeight: emphasize ? FontWeight.w600 : FontWeight.w400,
                color: emphasize ? theme.textPrimary : theme.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            value,
            style: ThemeTypography.metaStyle(
              color: emphasize ? theme.accent : theme.textPrimary,
              fontSize: emphasize ? 13.5 : 12.8,
              fontWeight: emphasize ? FontWeight.w600 : FontWeight.w500,
            ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
          ),
        ],
      ),
    );
  }

  String _formatBytes(int bytes) => LibraryMaintenanceHelper.formatBytes(bytes);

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
        fetchNative: widget.mediaService.fetchNativeDiagnostics,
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

  Future<({bool confirmed, bool replaceLocalVault})?> _showRestorePreviewDialog(
    BackupInspectResult info, {
    required bool localHasVault,
  }) {
    final theme = _liveTheme;
    final metaParts = <String>[];
    if (info.isEncrypted) {
      metaParts.add('密码加密备份');
    }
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
    if (info.trashCount > 0) {
      metaParts.add('含回收站 ${info.trashCount} 项');
    }

    final previewSummary = info.customAudioCount > 0
        ? '将恢复 ${info.albumCount} 本相册 · ${info.photoCount} 张照片（含 ${info.motionPhotoCount} 张动态照片）· ${info.customAudioCount} 首专属配乐 · ${info.whisperCount} 条悄悄话（会替换当前画廊内容）'
        : '将恢复 ${info.albumCount} 本相册 · ${info.photoCount} 张照片（含 ${info.motionPhotoCount} 张动态照片）· ${info.whisperCount} 条悄悄话（会替换当前画廊内容）';

    var replaceLocalVault = false;

    return showDialog<({bool confirmed, bool replaceLocalVault})>(
      context: context,
      builder: (dCtx) {
        return StatefulBuilder(
          builder: (dCtx, setDialogState) {
            return GalleryActionDialog(
              key: const Key('backup_restore_preview_dialog'),
              theme: theme,
              insetPadding: _adaptiveSettingsDialogInsetPadding(dCtx),
              title: Text(
                '确认从备份恢复画廊？',
                style: AppTheme.chapterQuoteStyle.copyWith(
                  fontSize: 17,
                  color: theme.textPrimary,
                ),
              ),
              content: Column(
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
                        fontFeatures: ThemeTypography.tabularFigures,
                      ),
                    ),
                  ],
                  if (!info.hasVault && localHasVault) ...<Widget>[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        color: theme.accent.withValues(
                          alpha: theme.isLight ? 0.10 : 0.16,
                        ),
                        border: Border.all(
                          color: theme.accent.withValues(alpha: 0.35),
                          width: 0.7,
                        ),
                      ),
                      child: Text(
                        '该备份不含隐私暗室数据，恢复公开画廊后将完整保留本机隐私暗室。',
                        style: AppTheme.secondaryMetaStyle.copyWith(
                          fontSize: 11.8,
                          height: 1.45,
                          color: theme.textPrimary,
                        ),
                      ),
                    ),
                  ],
                  if (info.hasVault) ...<Widget>[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        color: theme.cardSurfaceBg,
                        border: Border.all(
                          color: theme.cardBorderColor,
                          width: 0.7,
                        ),
                      ),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  '覆盖本机隐私暗室（含 ${info.vaultItemCount} 项）',
                                  style: AppTheme.bodyStyle.copyWith(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w500,
                                    color: theme.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '默认关闭，保留本机现有暗室内容',
                                  style: AppTheme.secondaryMetaStyle.copyWith(
                                    fontSize: 11,
                                    color: theme.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          PureSwitch(
                            switchKey: const Key(
                              'backup_restore_replace_vault_switch',
                            ),
                            value: replaceLocalVault,
                            theme: theme,
                            onChanged: (v) =>
                                setDialogState(() => replaceLocalVault = v),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Text(
                    '恢复前将暂停后台写入并校验完整性；若中途异常将完整回滚，保留现有画廊。',
                    style: AppTheme.secondaryMetaStyle.copyWith(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                ],
              ),
              actions: GalleryModalActionRow(
                theme: theme,
                secondaryLabel: '取消',
                primaryLabel: '确认恢复',
                primaryKey: const Key('backup_restore_confirm_btn'),
                onSecondary: () {
                  if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                  Navigator.of(dCtx)
                      .pop((confirmed: false, replaceLocalVault: false));
                },
                onPrimary: () {
                  if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                  Navigator.of(dCtx).pop((
                    confirmed: true,
                    replaceLocalVault: replaceLocalVault,
                  ));
                },
              ),
            );
          },
        );
      },
    );
  }

  Color _segmentColorFor(StorageSegmentKind kind, AdaptivePhotoTheme theme) {
    return switch (kind) {
      StorageSegmentKind.photos => theme.accent,
      StorageSegmentKind.motion => const Color(0xFF5D8AA8),
      StorageSegmentKind.audioAndVoice => const Color(0xFFD68C59),
      StorageSegmentKind.vault => const Color(0xFF8B6E99),
      StorageSegmentKind.cacheAndIndex => const Color(0xFF7D9A86),
    };
  }

  Widget _buildSegmentedStorageBar(
    StorageDashboardSnapshot snapshot,
    AdaptivePhotoTheme theme, {
    bool reduceMotion = false,
  }) {
    final visibleSegments = snapshot.segments
        .where((seg) => seg.bytes > 0)
        .toList(growable: false);

    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: Container(
        key: const Key('settings_storage_segmented_bar'),
        height: 8,
        color: theme.surfaceSecondary,
        child: visibleSegments.isEmpty
            ? const SizedBox.expand()
            : Row(
                children: <Widget>[
                  for (var i = 0; i < visibleSegments.length; i++) ...<Widget>[
                    if (i > 0)
                      Container(
                        width: 1.5,
                        color: theme.paperFrameBg,
                      ),
                    Expanded(
                      flex: (visibleSegments[i].ratio * 1000).round().clamp(
                        18,
                        1000,
                      ),
                      child: AnimatedContainer(
                        duration: reduceMotion
                            ? Duration.zero
                            : AppMotion.quickSwitch,
                        curve: AppMotion.switchCurve,
                        color: _segmentColorFor(visibleSegments[i].kind, theme),
                      ),
                    ),
                  ],
                ],
              ),
      ),
    );
  }

  Widget _buildStorageDashboardCard(
    AdaptivePhotoTheme theme,
    VaultStore? vaultStore, {
    required bool reduceMotion,
  }) {
    final showVaultSize =
        vaultStore?.isUnlocked == true && !vaultStore!.isDecoyMode;
    final voiceNotes = widget.interactionStore.voiceNotesSnapshot;
    final voiceBytes = voiceNotes.values.fold<int>(
      0,
      (sum, item) => sum + item.fileSizeBytes,
    );
    final StorageHealthReport? auditReport = _lastAuditReport;
    final int resolvedVoiceCount =
        auditReport != null &&
            (auditReport.voiceNoteCount > 0 || auditReport.voiceNoteBytes > 0)
        ? auditReport.voiceNoteCount
        : voiceNotes.length;
    final int resolvedVoiceBytes =
        auditReport != null &&
            (auditReport.voiceNoteCount > 0 || auditReport.voiceNoteBytes > 0)
        ? auditReport.voiceNoteBytes
        : voiceBytes;
    final snapshot = auditReport != null
        ? LibraryMaintenanceHelper.buildFromHealthReport(
            StorageHealthReport(
              orphanCount: auditReport.orphanCount,
              orphanBytes: auditReport.orphanBytes,
              reclaimedBytes: auditReport.reclaimedBytes,
              photoCount: auditReport.photoCount,
              photoBytes: auditReport.photoBytes,
              motionBytes: auditReport.motionBytes,
              audioCount: auditReport.audioCount,
              audioBytes: auditReport.audioBytes,
              voiceNoteCount: auditReport.voiceNoteCount,
              voiceNoteBytes: auditReport.voiceNoteBytes,
              thumbCacheBytes:
                  auditReport.thumbCacheBytes +
                  auditReport.thumbPyramidBytes +
                  auditReport.syncBlobsBytes,
              thumbPyramidBytes: auditReport.thumbPyramidBytes,
              syncBlobsBytes: auditReport.syncBlobsBytes,
              vaultBytes: auditReport.vaultBytes,
            ),
            includeVault: showVaultSize,
            voiceNoteCount: resolvedVoiceCount,
            voiceNoteBytes: resolvedVoiceBytes,
          )
        : LibraryMaintenanceHelper.buildLocalEstimate(
            albums: widget.libraryStore.albums,
            trashEstimatedBytes: widget.libraryStore.trashEstimatedBytes,
            voiceNoteCount: voiceNotes.length,
            voiceNoteBytes: voiceBytes,
          );

    return OpticalSurfaceCard(
      key: const Key('settings_storage_dashboard_card'),
      theme: theme,
      borderRadius: 18,
      compact: true,
      suppressShadow: true,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '存储空间概览',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: theme.textPrimary,
                        fontSize: 13.8,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      snapshot.isEstimated ? '本地空间估算' : snapshot.healthLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: snapshot.hasOrphans
                            ? theme.accent
                            : theme.textSecondary,
                        fontSize: 11.4,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                flex: 0,
                child: Text(
                  _formatBytes(snapshot.visibleTotalBytes),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.numeralStyle(
                    color: theme.textPrimary,
                    fontSize: 16.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _buildSegmentedStorageBar(
            snapshot,
            theme,
            reduceMotion: reduceMotion,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              SpringPressable(
                key: const Key('settings_storage_quick_clean_btn'),
                onTap: (_busy || _auditingStorage)
                    ? null
                    : _handleStorageHealthAudit,
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.accent.withValues(
                      alpha: theme.isLight ? 0.12 : 0.22,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.cleaning_services_outlined,
                        size: 13.5,
                        color: theme.accent,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        _auditingStorage ? '体检中…' : '一键清理',
                        style: ThemeTypography.metaStyle(
                          color: theme.accent,
                          fontSize: 11.2,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SpringPressable(
                key: const Key('settings_storage_details_toggle'),
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  setState(
                    () => _storageDetailsExpanded = !_storageDetailsExpanded,
                  );
                },
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 5,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        _storageDetailsExpanded
                            ? '收起 5 舱明细'
                            : '展开 5 舱明细',
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 11.2,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        _storageDetailsExpanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 16,
                        color: theme.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (_storageDetailsExpanded) ...<Widget>[
            const SizedBox(height: 10),
            Wrap(
              key: const Key('settings_storage_segments_detail'),
              spacing: 12,
              runSpacing: 6,
              children: snapshot.segments
                  .map((seg) {
                    final StorageSlimFocusMode? slimFocus = switch (seg.kind) {
                      StorageSegmentKind.photos =>
                        StorageSlimFocusMode.allPhotos,
                      StorageSegmentKind.motion =>
                        StorageSlimFocusMode.motionOnly,
                      _ => null,
                    };
                    final row = Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Container(
                          width: 7.5,
                          height: 7.5,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _segmentColorFor(seg.kind, theme),
                          ),
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            '${seg.label} ${_formatBytes(seg.bytes)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.monoMetaStyle(
                              color: theme.textSecondary,
                              fontSize: 11.0,
                            ),
                          ),
                        ),
                        if (slimFocus != null) ...<Widget>[
                          const SizedBox(width: 2),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 13,
                            color: theme.textSecondary.withValues(alpha: 0.72),
                          ),
                        ],
                      ],
                    );
                    if (slimFocus == null) return row;
                    final segKey = seg.kind == StorageSegmentKind.photos
                        ? const Key('settings_storage_segment_photos_btn')
                        : const Key('settings_storage_segment_motion_btn');
                    return SpringPressable(
                      key: segKey,
                      onTap: (_busy || _auditingStorage || _migrating)
                          ? null
                          : () => unawaited(
                              _handleOpenStorageSlimSheet(slimFocus),
                            ),
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 2,
                          vertical: 1,
                        ),
                        child: row,
                      ),
                    );
                  })
                  .toList(growable: false),
            ),
            SettingsVisionHealthTile(
              library: widget.libraryStore,
              interactions: widget.interactionStore,
              theme: theme,
              busy: _busy || _auditingStorage,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildV10ExperienceSection(AdaptivePhotoTheme theme) {
    final store = widget.libraryStore;
    return Column(
      key: const Key('settings_v10_experience_section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _buildSwitchTile(
          switchKey: const Key('settings_high_contrast_text_switch'),
          icon: Icons.contrast_rounded,
          title: '字迹加清',
          subtitle: '提高辅助文字和边框对比度，也跟随系统高对比度设置',
          value: store.highContrastTextEnabled,
          theme: theme,
          disabled: _busy,
          onChanged: store.setHighContrastTextEnabled,
        ),
        const SizedBox(height: 8),
        _buildSwitchTile(
          switchKey: const Key('settings_always_intro_switch'),
          icon: Icons.auto_awesome_outlined,
          title: '每次开场仪式',
          subtitle: '关闭后日常 0 秒直入画廊，首装与纪念日仍自动呈献',
          value: store.alwaysShowIntroRitual,
          theme: theme,
          disabled: _busy,
          onChanged: (enabled) {
            V3HapticsBridge.trigger('light_tap');
            store.setAlwaysShowIntroRitual(enabled);
          },
        ),
        const SizedBox(height: 8),
        _buildSwitchTile(
          switchKey: const Key('settings_pinch_sound_switch'),
          icon: Icons.tune_rounded,
          title: '缩放机械段落音效',
          subtitle: '双指跨档切换网格时伴随极轻光学拨盘微响',
          value: store.pinchDetentSoundEnabled,
          theme: theme,
          disabled: _busy,
          onChanged: (enabled) {
            V3HapticsBridge.trigger('light_tap');
            store.setPinchDetentSoundEnabled(enabled);
          },
        ),
        const SizedBox(height: 8),
        _buildSwitchTile(
          switchKey: const Key('settings_viewer_double_tap_zoom_switch'),
          icon: Icons.zoom_in_rounded,
          title: '看图双击精准缩放',
          subtitle: '开启后双击画面以落点精准放大；关闭保持双击比心',
          value: store.viewerDoubleTapZooms,
          theme: theme,
          disabled: _busy,
          onChanged: (enabled) {
            V3HapticsBridge.trigger('light_tap');
            store.setViewerDoubleTapZooms(enabled);
          },
        ),
        const SizedBox(height: 8),
        _buildSwitchTile(
          switchKey: const Key('settings_live_auto_preview_switch'),
          icon: Icons.motion_photos_on_outlined,
          title: '实况照片自动轻动',
          subtitle: '停留在实况照片时静音预览，长按播放原声',
          value: MotionPlaybackPreferences.instance.autoPreview,
          theme: theme,
          disabled: _busy,
          onChanged: (enabled) {
            V3HapticsBridge.trigger('light_tap');
            unawaited(MotionPlaybackPreferences.instance.setAutoPreview(enabled));
          },
        ),
        const SizedBox(height: 8),
        _buildSwitchTile(
          switchKey: const Key('settings_recents_blur_switch'),
          icon: Icons.blur_on_rounded,
          title: '多任务栏隐私模糊防窥',
          subtitle: '切到系统多任务预览时自动覆上极净纯色模糊遮罩',
          value: store.privacyRecentsBlurEnabled,
          theme: theme,
          disabled: _busy,
          onChanged: (enabled) {
            V3HapticsBridge.trigger('light_tap');
            store.setPrivacyRecentsBlurEnabled(enabled);
          },
        ),
        const SizedBox(height: 8),
        _buildSwitchTile(
          switchKey: const Key('settings_vault_facedown_lock_switch'),
          icon: Icons.screen_lock_rotation_rounded,
          title: '暗室扣桌翻转秒锁',
          subtitle: '浏览暗室时将设备屏幕朝下扣放即刻无声上锁退出',
          value: store.vaultFaceDownLockEnabled,
          theme: theme,
          disabled: _busy,
          onChanged: (enabled) {
            V3HapticsBridge.trigger('light_tap');
            store.setVaultFaceDownLockEnabled(enabled);
          },
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final vaultStore = _cachedVaultStore;
    final visionService = OfflineVisionService.instance;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Listenable effectiveListenable =
        _mergedListenable ?? widget.libraryStore;

    return PopScope(
      canPop: !_busy,
      child: AnimatedBuilder(
        animation: effectiveListenable,
        builder: (context, _) {
          final theme = _liveTheme;
          final spaceSaver = widget.libraryStore.spaceSaverEnabled;
          final trashCount = widget.libraryStore.trashCount;
          final vaultInitialized = vaultStore?.isInitialized == true;
          final vaultUnlocked = vaultStore?.isUnlocked == true;
          final screenSecure = vaultStore?.screenSecureEnabled == true;
          final vaultSubtitle = vaultInitialized
              ? (vaultUnlocked ? '已开启 · 当前已解锁' : '已开启 · 已锁定保护')
              : '未开启 · 本地加密私密相册分舱';

          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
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
                      const SizedBox(height: 6),
                      SettingsQuickHubGrid(
                        theme: theme,
                        trashCount: trashCount,
                        vaultSubtitle: vaultSubtitle,
                        busy: _busy,
                        onOpenTrashBin: _handleOpenTrashBin,
                        onOpenVault: _handleOpenVaultGate,
                        onOpenWidgetStudio: _handleOpenWidgetStudio,
                        onOpenClockAlbum: widget.onOpenClockAlbum != null
                            ? _handleOpenClockAlbum
                            : null,
                        onQuickBackup: widget.onOpenClockAlbum == null
                            ? () => _scrollToSection('backup')
                            : null,
                      ),
                      const SizedBox(height: 4),
                      SettingsAnchorBar(
                        theme: theme,
                        activeAnchorId: _activeAnchorId,
                        onSelectAnchor: _scrollToSection,
                      ),
                      const SizedBox(height: 6),
                      _buildSectionTitle('存储优化', theme),
                      const SizedBox(height: 6),
                      _buildSwitchTile(
                        switchKey: const Key('settings_space_saver_switch'),
                        icon: Icons.photo_size_select_large_rounded,
                        title: '节省手机空间（自动温和压缩超大原图）',
                        subtitle: '默认关闭保留原图；动态照片与动图自动原样保留',
                        value: spaceSaver,
                        theme: theme,
                        disabled: _busy,
                        onChanged: (enabled) {
                          V3HapticsBridge.trigger('light_tap');
                          widget.libraryStore.setSpaceSaverEnabled(enabled);
                        },
                      ),
                      const SizedBox(height: 14),
                      KeyedSubtree(
                        key: _backupSectionKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            _buildSectionTitle('离线换机与整库备份', theme),
                            const SizedBox(height: 8),
                            if (_pendingImportReviewId != null &&
                                !GuestShowcaseLockController.instance.locked) ...<Widget>[
                              _buildActionTile(
                                key: const Key('settings_pending_import_review'),
                                icon: Icons.fact_check_outlined,
                                title: '核实保留的导入记录',
                                subtitle: '恢复后有导入记录归属待核实',
                                theme: theme,
                                disabled: _busy,
                                onTap: _handlePendingImportReview,
                              ),
                              const SizedBox(height: 8),
                            ],
                            _buildActionTile(
                              key: const Key('settings_export_backup_btn'),
                              icon: Icons.archive_outlined,
                              title: '导出整库备份',
                              subtitle: '将相册与照片打包导出，支持密码加密保护',
                              theme: theme,
                              disabled: _busy,
                              onTap: _handleExportBackup,
                            ),
                            const SizedBox(height: 8),
                            _buildActionTile(
                              key: const Key('settings_restore_backup_btn'),
                              icon: Icons.restore_page_outlined,
                              title: '从备份恢复',
                              subtitle: '选择备份文件还原，支持密码加密备份解锁与失败回滚',
                              theme: theme,
                              disabled: _busy,
                              onTap: _handleRestoreBackup,
                            ),
                            const SizedBox(height: 8),
                            _buildActionTile(
                              key: const Key('settings_unseal_envelope_btn'),
                              icon: Icons.mark_email_read_outlined,
                              title: '打开好友发来的相册 / 时光信',
                              subtitle: '选择好友发来的相册或时光信文件并导入画廊',
                              theme: theme,
                              disabled: _busy,
                              onTap: _handleOpenWaxEnvelopeUnseal,
                            ),
                            const SizedBox(height: 8),
                            _buildActionTile(
                              key: const Key('settings_lan_migration_send'),
                              icon: Icons.qr_code_rounded,
                              title: '旧手机 · 生成换机码',
                              subtitle: '通过同一个 Wi-Fi 或热点直传整库',
                              theme: theme,
                              disabled: _busy,
                              onTap: _handleLanMigrationSend,
                            ),
                            const SizedBox(height: 8),
                            _buildActionTile(
                              key: const Key('settings_lan_migration_receive'),
                              icon: Icons.qr_code_scanner_rounded,
                              title: '新手机 · 扫码接收',
                              subtitle: '接收并逐项校验照片、留声和暗室数据',
                              theme: theme,
                              disabled: _busy,
                              onTap: _handleLanMigrationReceive,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      _buildSectionTitle('双人同框共管', theme),
                      const SizedBox(height: 8),
                      _buildCoupleCoManagementSection(theme),
                      const SizedBox(height: 14),
                      KeyedSubtree(
                        key: _experienceSectionKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            _buildSectionTitle('体验精修与隐私防窥', theme),
                            const SizedBox(height: 8),
                            _buildV10ExperienceSection(theme),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      _buildSectionTitle('离线智能识图', theme),
                      const SizedBox(height: 8),
                      _buildOfflineVisionCard(theme, visionService),
                      const SizedBox(height: 14),
                      KeyedSubtree(
                        key: _storageSectionKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            _buildSectionTitle('存储与隐私', theme),
                            const SizedBox(height: 8),
                            _buildStorageDashboardCard(
                              theme,
                              vaultStore,
                              reduceMotion: reduceMotion,
                            ),
                            if (vaultStore != null) ...<Widget>[
                              const SizedBox(height: 8),
                              KeyedSubtree(
                                key: _privacySectionKey,
                                child: _buildSwitchTile(
                                  switchKey: const Key(
                                    'settings_screen_secure_switch',
                                  ),
                                  icon: Icons.phonelink_lock_outlined,
                                  title: '防截屏保护',
                                  subtitle: '禁止系统截屏与多任务预览泄露私密画面',
                                  value: screenSecure,
                                  theme: theme,
                                  disabled: _busy,
                                  onChanged: (enabled) {
                                    V3HapticsBridge.trigger('light_tap');
                                    unawaited(
                                      vaultStore
                                          .setScreenSecure(enabled)
                                          .then<void>((_) {})
                                          .catchError((Object _) {}),
                                    );
                                  },
                                ),
                              ),
                            ] else
                              SizedBox(key: _privacySectionKey, height: 0),
                            const SizedBox(height: 8),
                            _buildActionTile(
                              key: const Key('settings_storage_audit_tile'),
                              icon: Icons.cleaning_services_outlined,
                              title: '清理多余缓存与残留文件',
                              subtitle: _auditingStorage
                                  ? '正在统计相册占用与残留文件…'
                                  : '统计照片、实况与缓存占用，清理不再使用的残留文件',
                              theme: theme,
                              disabled: _busy || _auditingStorage,
                              onTap: _handleStorageHealthAudit,
                            ),
                            const SizedBox(height: 8),
                            _buildActionTile(
                              key: const Key('settings_v124_import_triage_tile'),
                              icon: Icons.fact_check_outlined,
                              title: '导入报告与最近整理',
                              subtitle: '查看上次导入失败项重试，继续按日期整理新导入照片',
                              theme: theme,
                              disabled: _busy,
                              onTap: () => unawaited(
                                showV124ImportTriageSheet(
                                  context,
                                  bridge: widget.coupleLibraryBridge,
                                  theme: theme,
                                  libraryStore: widget.libraryStore,
                                  coupleSpaceStore: widget.coupleSpaceStore,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      _buildAdvancedMaintenanceSection(
                        theme,
                        visionService,
                        reduceMotion: reduceMotion,
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 4),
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
                      '与你同框 · V12.5.0',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.monoMetaStyle(
                        fontSize: 11.4,
                        letterSpacing: 1.0,
                        color: theme.textSecondary.withValues(alpha: 0.72),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildCoupleCoManagementSection(AdaptivePhotoTheme theme) {
    final store = widget.coupleSpaceStore;
    final bool isPaired = store?.isPaired == true;
    final PartnerUnboundNotice? unboundNotice =
        store?.hasUnreadPartnerUnboundNotice == true
        ? store?.partnerUnboundNotice
        : null;
    final String partnerName =
        store?.space.partner?.displayName.trim().isNotEmpty == true
        ? store!.space.partner!.displayName.trim()
        : 'Ta';
    final String unboundInitiator =
        unboundNotice != null &&
            unboundNotice.initiatorDisplayName.trim().isNotEmpty
        ? unboundNotice.initiatorDisplayName.trim()
        : 'Ta';
    final int deviceCount = store?.space.deviceCount ?? 1;
    final int pendingCount = store?.pendingOfflineOpCount ?? 0;
    final int unreadActivities = store?.unreadActivityCount ?? 0;
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final int sharedTrashCount =
        store?.mergeEngine.trashBin.values
            .where((e) => !e.isRestored && !e.isExpiredAt(nowMs))
            .length ??
        0;
    final bool needsAttention =
        isPaired && store?.syncStatus == CoupleSyncStatus.attentionNeeded;

    final String subtitle;
    if (isPaired) {
      final parts = <String>[
        '已与 $partnerName 共管',
        '$deviceCount 台设备',
        if (pendingCount > 0) '待传 $pendingCount 项',
        if (sharedTrashCount > 0) '回收站 $sharedTrashCount 项',
      ];
      subtitle = parts.join(' · ');
    } else if (unboundNotice != null) {
      subtitle = '「$unboundInitiator 已解除双人绑定 · 查看详情」';
    } else {
      subtitle = '未配对 · 单人纯离线';
    }

    final String badgeText = isPaired
        ? store!.syncStatus.label
        : (unboundNotice != null ? '已解绑' : '0 外联');

    final Color iconAccent = unboundNotice != null && !isPaired
        ? theme.warmGoldInk
        : (needsAttention
              ? theme.amberInk
              : (isPaired ? theme.successColor : theme.accent));

    final Color badgeBg = needsAttention
        ? theme.amberInk.withValues(alpha: theme.isLight ? 0.14 : 0.22)
        : (isPaired
              ? theme.successColor.withValues(alpha: theme.isLight ? 0.14 : 0.22)
              : (unboundNotice != null
                    ? theme.warmGoldInk.withValues(
                        alpha: theme.isLight ? 0.14 : 0.22,
                      )
                    : theme.surfaceSecondary));
    final Color badgeFg = needsAttention
        ? theme.amberInk
        : (isPaired
              ? theme.successColor
              : (unboundNotice != null
                    ? theme.warmGoldInk
                    : theme.textSecondary));

    final List<({String label, bool interactive, VoidCallback? onTap})>
    summaryChips;
    if (isPaired) {
      summaryChips = <({String label, bool interactive, VoidCallback? onTap})>[
        (
          label: '待传 $pendingCount 项',
          interactive: true,
          onTap: _busy ? null : _handleOpenCoupleSyncQuickEntry,
        ),
        (
          label: '回收站 $sharedTrashCount 项',
          interactive: true,
          onTap: _busy ? null : _handleOpenCoupleActivityQuickEntry,
        ),
        if (unreadActivities > 0)
          (
            label: '动态待阅 $unreadActivities 条',
            interactive: true,
            onTap: _busy ? null : _handleOpenCoupleActivityQuickEntry,
          )
        else
          (
            label: '流量 ${_formatAuditBytes(store!.trafficAudit.totalBytes)}',
            interactive: true,
            onTap: _busy ? null : _handleOpenCoupleSyncQuickEntry,
          ),
      ];
    } else if (unboundNotice != null) {
      summaryChips =
          const <({String label, bool interactive, VoidCallback? onTap})>[
            (label: '本地回忆完整保留', interactive: false, onTap: null),
            (label: '单人休眠 · 0 B 外联', interactive: false, onTap: null),
          ];
    } else {
      summaryChips =
          const <({String label, bool interactive, VoidCallback? onTap})>[
            (label: '单人休眠 · 0 B 外联', interactive: false, onTap: null),
            (label: '火漆扫码配对', interactive: false, onTap: null),
            (label: '多端同框共管', interactive: false, onTap: null),
          ];
    }

    return OpticalSurfaceCard(
      key: const Key('settings_couple_co_management_card'),
      theme: theme,
      borderRadius: 18,
      compact: true,
      suppressShadow: true,
      padding: EdgeInsets.zero,
      child: Opacity(
        opacity: _busy ? 0.55 : 1.0,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Semantics(
              button: true,
              enabled: !_busy,
              label: '双人同框共管中心，$subtitle',
              child: SpringPressable(
                key: const Key('settings_couple_space_hub_tile'),
                onTap: _busy ? null : _handleOpenCoupleCoManageCenter,
                borderRadius: 18,
                pressedScale: 0.988,
                rippleColor: theme.accent,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 13, 12, 10),
                  child: Row(
                    children: <Widget>[
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: iconAccent.withValues(
                            alpha: theme.isLight ? 0.13 : 0.22,
                          ),
                          border: Border.all(
                            color: iconAccent.withValues(alpha: 0.28),
                            width: 0.6,
                          ),
                        ),
                        child: Icon(
                          unboundNotice != null && !isPaired
                              ? Icons.link_off_rounded
                              : (isPaired
                                    ? Icons.favorite_rounded
                                    : Icons.favorite_outline_rounded),
                          size: 19,
                          color: iconAccent,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              '双人同框共管中心',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.bodyStyle(
                                fontSize: 14.4,
                                fontWeight: FontWeight.w600,
                                color: theme.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2.5),
                            Text(
                              subtitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.editorialCaptionStyle(
                                fontSize: 11.8,
                                color: theme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        flex: 0,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 96),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8.5,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: badgeBg,
                            ),
                            child: Text(
                              badgeText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.monoMetaStyle(
                                color: badgeFg,
                                fontSize: 10.6,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 19,
                        color: theme.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                14,
                0,
                12,
                isPaired ? 5 : 13,
              ),
              child: Wrap(
                spacing: 6,
                runSpacing: isPaired ? 0 : 6,
                children: summaryChips
                    .map((chip) {
                      final Widget pill = Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8.5,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.surfaceSecondary.withValues(
                            alpha: theme.isLight ? 0.65 : 0.72,
                          ),
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: 0.5,
                          ),
                        ),
                        child: Text(
                          chip.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.monoMetaStyle(
                            color: theme.textSecondary,
                            fontSize: 10.6,
                          ),
                        ),
                      );
                      if (!chip.interactive) {
                        return pill;
                      }
                      final bool chipEnabled = !_busy && chip.onTap != null;
                      return Semantics(
                        button: true,
                        enabled: chipEnabled,
                        excludeSemantics: true,
                        label: chip.label,
                        child: SpringPressable(
                          onTap: chipEnabled ? chip.onTap : null,
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              child: pill,
                            ),
                          ),
                        ),
                      );
                    })
                    .toList(growable: false),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatAuditBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  Widget _buildOfflineVisionCard(
    AdaptivePhotoTheme theme,
    OfflineVisionService visionService,
  ) {
    final enabled = visionService.isEnabled;
    final progress = visionService.progressNotifier.value;
    final running = visionService.isRunning;
    final String statusText;
    if (!enabled) {
      statusText = '已关闭 · 开启后按场景自动归类并加速搜索';
    } else if (!progress.isSupported) {
      statusText = '当前设备暂不支持智能识图，仍保留本地快速找图';
    } else if (running) {
      statusText =
          '正在本机整理画面 ${progress.indexedCount} / ${progress.totalCount} 张…';
    } else if (progress.totalCount > 0) {
      statusText = '已整理 ${progress.indexedCount} / ${progress.totalCount} 张照片';
    } else {
      statusText = '空闲时自动帮公开照片整理画面与搜索记录';
    }

    return OpticalSurfaceCard(
      key: const Key('settings_offline_vision_card'),
      theme: theme,
      borderRadius: 18,
      compact: true,
      suppressShadow: true,
      padding: const EdgeInsets.fromLTRB(14, 11, 12, 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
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
                child: Icon(
                  Icons.auto_awesome_outlined,
                  size: 19,
                  color: theme.accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '离线智能识图',
                      style: AppTheme.bodyStyle.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: theme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2.5),
                    Text(
                      '100% 本机离线推理，照片永不离机',
                      style: AppTheme.secondaryMetaStyle.copyWith(
                        fontSize: 11.4,
                        color: theme.accent,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      statusText,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.secondaryMetaStyle.copyWith(
                        fontSize: 11.2,
                        color: theme.textSecondary,
                        fontFeatures: ThemeTypography.tabularFigures,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              PureSwitch(
                switchKey: const Key('settings_offline_vision_switch'),
                value: enabled,
                theme: theme,
                onChanged: _busy
                    ? null
                    : (next) {
                        V3HapticsBridge.trigger('light_tap');
                        visionService.setEnabled(next);
                        if (next) {
                          unawaited(
                            visionService.scheduleIdleIndexing(
                              widget.libraryStore,
                              widget.interactionStore,
                            ),
                          );
                        }
                      },
              ),
            ],
          ),
          if (enabled && progress.totalCount > 0) ...<Widget>[
            const SizedBox(height: 9),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: Container(
                height: 4.5,
                color: theme.surfaceSecondary,
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: progress.fraction,
                  child: Container(color: theme.accent),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAdvancedMaintenanceSection(
    AdaptivePhotoTheme theme,
    OfflineVisionService visionService, {
    required bool reduceMotion,
  }) {
    final enabled = visionService.isEnabled;
    final progress = visionService.progressNotifier.value;
    final Duration duration =
        reduceMotion ? Duration.zero : AppMotion.quickSwitch;

    return OpticalSurfaceCard(
      key: const Key('settings_advanced_maintenance_section'),
      theme: theme,
      borderRadius: 18,
      compact: true,
      suppressShadow: true,
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Semantics(
            button: true,
            expanded: _advancedMaintenanceExpanded,
            label: '高级维护，展开或收起搜索索引维护选项',
            child: SpringPressable(
              key: const Key('settings_advanced_maintenance_toggle'),
              onTap: () {
                V3HapticsBridge.trigger('light_tap');
                setState(
                  () => _advancedMaintenanceExpanded =
                      !_advancedMaintenanceExpanded,
                );
              },
              borderRadius: 18,
              rippleColor: theme.accent,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
                child: Row(
                  children: <Widget>[
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: theme.surfaceSecondary,
                      ),
                      child: Icon(
                        Icons.build_circle_outlined,
                        size: 19,
                        color: theme.textSecondary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '高级维护',
                            style: ThemeTypography.bodyStyle(
                              fontSize: 13.8,
                              fontWeight: FontWeight.w500,
                              color: theme.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '搜索不到新照片时可在此重新整理记录',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.editorialCaptionStyle(
                              fontSize: 11.4,
                              color: theme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    AnimatedRotation(
                      turns: _advancedMaintenanceExpanded ? 0.5 : 0.0,
                      duration: duration,
                      curve: AppMotion.switchCurve,
                      child: Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 20,
                        color: theme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          ClipRect(
            child: AnimatedAlign(
              alignment: Alignment.topCenter,
              heightFactor: _advancedMaintenanceExpanded ? 1.0 : 0.0,
              duration: duration,
              curve: AppMotion.switchCurve,
              child: ExcludeSemantics(
                excluding: !_advancedMaintenanceExpanded,
                child: IgnorePointer(
                  ignoring: !_advancedMaintenanceExpanded,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Divider(height: 12, color: theme.dividerColor),
                        Text(
                          progress.totalCount > 0
                              ? '本地搜索索引：已整理 ${progress.indexedCount} / ${progress.totalCount} 帧'
                              : '本地搜索索引待首次整理',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.monoMetaStyle(
                            color: theme.textSecondary,
                            fontSize: 11.2,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Semantics(
                            button: true,
                            enabled: !_busy && enabled,
                            excludeSemantics: true,
                            label: '一键重建索引',
                            child: GestureDetector(
                              key: const Key('settings_rebuild_vision_index_btn'),
                              behavior: HitTestBehavior.opaque,
                              onTap: _busy || !enabled
                                  ? null
                                  : () {
                                      V3HapticsBridge.trigger('light_tap');
                                      _showToast(
                                        '已启动重新整理照片搜索记录',
                                        icon: Icons.auto_awesome_outlined,
                                      );
                                      unawaited(
                                        visionService.scheduleIdleIndexing(
                                          widget.libraryStore,
                                          widget.interactionStore,
                                          forceReindex: true,
                                        ),
                                      );
                                    },
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minWidth: 44,
                                  minHeight: 44,
                                ),
                                child: Center(
                                  widthFactor: 1.0,
                                  child: Opacity(
                                    opacity: (_busy || !enabled) ? 0.45 : 1.0,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(999),
                                        color: theme.surfaceSecondary,
                                        border: Border.all(
                                          color: theme.cardBorderColor,
                                          width: theme.cardBorderWidth,
                                        ),
                                      ),
                                      child: Text(
                                        '重新整理搜索索引',
                                        style: ThemeTypography.metaStyle(
                                          color: theme.textPrimary,
                                          fontSize: 11.4,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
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
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSwitchTile({
    required Key switchKey,
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required AdaptivePhotoTheme theme,
    required bool disabled,
    required ValueChanged<bool> onChanged,
  }) {
    return OpticalSurfaceCard(
      theme: theme,
      borderRadius: 18,
      compact: true,
      suppressShadow: true,
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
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
                  style: ThemeTypography.bodyStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: theme.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: ThemeTypography.editorialCaptionStyle(
                    fontSize: 11.6,
                    color: theme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          PureSwitch(
            switchKey: switchKey,
            value: value,
            theme: theme,
            onChanged: disabled ? null : onChanged,
          ),
        ],
      ),
    );
  }

  Widget _buildLibraryOverviewBar(AdaptivePhotoTheme theme) {
    final albumCount = widget.libraryStore.albums.length;
    final photoCount = widget.libraryStore.allPhotoEntries().length;
    final motionCount = widget.libraryStore.motionPhotoCount;
    return OpticalSurfaceCard(
      theme: theme,
      borderRadius: 16,
      compact: true,
      suppressShadow: true,
      color: theme.surfaceSecondary.withValues(
        alpha: theme.isLight ? 0.65 : 0.72,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: <Widget>[
          Icon(Icons.auto_stories_outlined, size: 16, color: theme.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '$albumCount 本影集 · $photoCount 帧回忆 · $motionCount 帧动态',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.monoMetaStyle(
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
              Flexible(
                flex: 0,
                child: Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    fontSize: 11.5,
                    color: theme.textSecondary,
                    fontFeatures: ThemeTypography.tabularFigures,
                  ),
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
    String? trailingBadge,
  }) {
    return Semantics(
      button: true,
      enabled: !disabled,
      label: trailingBadge == null ? '$title，$subtitle' : '$title，$subtitle，$trailingBadge',
      child: Opacity(
        opacity: disabled ? 0.55 : 1.0,
        child: SpringPressable(
          key: key,
          onTap: disabled ? null : onTap,
          borderRadius: 18,
          pressedScale: 0.985,
          rippleColor: theme.accent,
          child: OpticalSurfaceCard(
            theme: theme,
            borderRadius: 18,
            compact: true,
            suppressShadow: true,
            padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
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
                if (trailingBadge != null) ...<Widget>[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2.5,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: theme.accent.withValues(
                        alpha: theme.isLight ? 0.14 : 0.24,
                      ),
                    ),
                    child: Text(
                      trailingBadge,
                      style: ThemeTypography.metaStyle(
                        color: theme.accent,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ),
                ],
                const SizedBox(width: 6),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 19,
                  color: theme.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}


