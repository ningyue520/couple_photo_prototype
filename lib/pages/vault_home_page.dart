import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/vault_model.dart';
import '../models/voice_note_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/tilt_sensor_service.dart';
import '../services/vault_service.dart';
import '../services/vault_store.dart';
import '../services/voice_note_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/vault_image_provider.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/framed_photo_shell.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';
import '../widgets/vault_setup_sheet.dart';
import '../widgets/voice_note_bar.dart';
import 'vault_gate_page.dart';
import 'viewer/viewer_overlay_chrome.dart';

/// 隐私暗室主空间页面：
/// - 主模式与伪装模式视觉、标题、空态文案与交互 100% 一致，严禁暴露身份差异；
/// - 全部图片通过 [VaultDecryptedImageProvider] 纯内存解密渲染，零明文落盘；
/// - 监听切后台自动重锁与主动上锁，一旦 `!vaultStore.isUnlocked` 当帧抹除明文并立即退出。
class VaultHomePage extends StatefulWidget {
  const VaultHomePage({
    super.key,
    required this.libraryStore,
    required this.interactionStore,
    this.vaultStore,
    this.gravityZListenable,
    this.faceDownHoldDuration = const Duration(milliseconds: 400),
    this.promptBiometricAfterSetup = false,
  });

  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final VaultStore? vaultStore;

  /// 可选注入归一化重力 Z 轴监听源（测试环境模拟扣桌翻转信号；默认绑定 [TiltSensorService.instance.gravityZ]）。
  final ValueListenable<double>? gravityZListenable;

  /// 扣桌翻转触发无声锁定的最小持续时长（默认 400ms）。
  final Duration faceDownHoldDuration;

  /// 首次设密刚完成进入暗室时，轻弹一次指纹 / 面容快速解锁确认条。
  final bool promptBiometricAfterSetup;

  @override
  State<VaultHomePage> createState() => _VaultHomePageState();
}

enum _VaultMediaFilter { all, photos, motion }

class _VaultHomePageState extends State<VaultHomePage> {
  VaultStore? _boundVaultStore;
  FaceDownLockMonitor? _faceDownMonitor;
  bool _syncedScreenSecure = false;
  bool _exitingOnLock = false;
  bool _isSelecting = false;
  bool _actionBusy = false;
  bool _resumingTransfers = false;
  bool _dismissedBiometricPrompt = false;
  bool _enablingBiometricPrompt = false;
  _VaultMediaFilter _mediaFilter = _VaultMediaFilter.all;
  final Set<String> _selectedIds = <String>{};

  @override
  void initState() {
    super.initState();
    widget.libraryStore.addListener(_onLibraryChanged);
    _startFaceDownMonitor();
  }

  void _startFaceDownMonitor() {
    _faceDownMonitor?.stop();
    _faceDownMonitor = FaceDownLockMonitor(
      gravityZListenable: widget.gravityZListenable,
      holdDuration: widget.faceDownHoldDuration,
      isEnabled: () =>
          mounted &&
          !_exitingOnLock &&
          widget.libraryStore.vaultFaceDownLockEnabled &&
          (_boundVaultStore?.isUnlocked ?? false),
      onFaceDownLock: _handleFaceDownSilentLock,
    )..start();
  }

  Future<void> _handleFaceDownSilentLock() async {
    final store = _boundVaultStore;
    if (!mounted || store == null || _exitingOnLock || !store.isUnlocked) {
      return;
    }
    // 物理防窥：扣桌翻转超过 400ms 时零声音、零震动，瞬间锁定并退出回阳光桌面。
    _exitingOnLock = true;
    setState(() {
      _isSelecting = false;
      _selectedIds.clear();
    });
    await store.lock();
    if (!mounted) return;
    _popOrReplaceWithGate(store);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final resolved = widget.vaultStore ?? VaultScope.maybeOf(context);
    if (!identical(_boundVaultStore, resolved)) {
      _boundVaultStore?.removeListener(_onVaultChanged);
      _boundVaultStore = resolved;
      _boundVaultStore?.addListener(_onVaultChanged);
    }
    if (!_syncedScreenSecure && resolved != null) {
      _syncedScreenSecure = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (!resolved.isUnlocked) {
          _exitAfterLock(resolved);
          return;
        }
        if (resolved.screenSecureEnabled) {
          unawaited(
            resolved.service
                .setScreenSecure(true)
                .then<void>((_) {})
                .catchError((Object _) {}),
          );
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant VaultHomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.libraryStore, widget.libraryStore)) {
      oldWidget.libraryStore.removeListener(_onLibraryChanged);
      widget.libraryStore.addListener(_onLibraryChanged);
    }
    if (!identical(oldWidget.vaultStore, widget.vaultStore)) {
      final resolved = widget.vaultStore ?? VaultScope.maybeOf(context);
      if (!identical(_boundVaultStore, resolved)) {
        _boundVaultStore?.removeListener(_onVaultChanged);
        _boundVaultStore = resolved;
        _boundVaultStore?.addListener(_onVaultChanged);
      }
    }
    if (!identical(oldWidget.gravityZListenable, widget.gravityZListenable) ||
        oldWidget.faceDownHoldDuration != widget.faceDownHoldDuration) {
      _startFaceDownMonitor();
    }
  }

  @override
  void dispose() {
    _faceDownMonitor?.stop();
    _faceDownMonitor = null;
    widget.libraryStore.removeListener(_onLibraryChanged);
    _boundVaultStore?.removeListener(_onVaultChanged);
    super.dispose();
  }

  void _onLibraryChanged() {
    if (mounted) setState(() {});
  }

  void _onVaultChanged() {
    if (!mounted) return;
    final store = _boundVaultStore;
    if (store == null) return;
    if (!store.isUnlocked) {
      _selectedIds.clear();
      _isSelecting = false;
      setState(() {});
      _exitAfterLock(store);
      return;
    }
    final validIds = store.items.map((e) => e.id).toSet();
    _selectedIds.removeWhere((id) => !validIds.contains(id));
    if (store.items.isEmpty) {
      _isSelecting = false;
    }
    setState(() {});
  }

  void _exitAfterLock(VaultStore store) {
    if (_exitingOnLock || !mounted) return;
    _exitingOnLock = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _popOrReplaceWithGate(store);
    });
  }

  void _popOrReplaceWithGate(VaultStore store) {
    if (!mounted) return;
    final nav = Navigator.of(context);
    final myRoute = ModalRoute.of(context);
    if (myRoute != null && !myRoute.isCurrent) {
      nav.popUntil((route) => identical(route, myRoute));
    }
    if (!mounted) return;
    if (nav.canPop()) {
      nav.pop();
    } else {
      nav.pushReplacement<void, void>(
        PageRouteBuilder<void>(
          transitionDuration: AppMotion.reducedMotionFade,
          pageBuilder: (_, _, _) => VaultGatePage(
            libraryStore: widget.libraryStore,
            interactionStore: widget.interactionStore,
            vaultStore: store,
          ),
          transitionsBuilder: (_, animation, _, child) =>
              FadeTransition(opacity: animation, child: child),
        ),
      );
    }
  }

  AdaptivePhotoTheme _currentTheme() {
    final themeId = widget.libraryStore.effectiveGalleryTheme();
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: themeId,
      ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
    );
  }

  Future<void> _handleLockNow(VaultStore store) async {
    if (_actionBusy || _exitingOnLock) return;
    V3HapticsBridge.trigger('magnetic_snap');
    _exitingOnLock = true;
    setState(() {
      _isSelecting = false;
      _selectedIds.clear();
    });
    await store.lock();
    if (!mounted) return;
    _popOrReplaceWithGate(store);
  }

  Future<void> _openSettings(
    VaultStore store,
    AdaptivePhotoTheme theme,
  ) async {
    if (_actionBusy) return;
    await VaultSetupSheet.show(
      context,
      vaultStore: store,
      theme: theme,
      isChangeMode: true,
    );
  }

  void _enterSelection({String? initialItemId}) {
    V3HapticsBridge.trigger('glass_switch');
    setState(() {
      _isSelecting = true;
      _selectedIds.clear();
      if (initialItemId != null) {
        _selectedIds.add(initialItemId);
      }
    });
  }

  void _exitSelection() {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _isSelecting = false;
      _selectedIds.clear();
    });
  }

  void _toggleSelection(String itemId) {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      if (!_selectedIds.remove(itemId)) {
        _selectedIds.add(itemId);
      }
    });
  }

  void _setMediaFilter(_VaultMediaFilter filter) {
    if (_actionBusy || _mediaFilter == filter) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _mediaFilter = filter;
      _selectedIds.clear();
    });
  }

  void _toggleSelectAll(List<VaultPhotoItem> items) {
    if (_actionBusy || items.isEmpty) return;
    V3HapticsBridge.trigger('light_tap');
    final bool allVisibleSelected = items.every(
      (item) => _selectedIds.contains(item.id),
    );
    setState(() {
      if (allVisibleSelected) {
        _selectedIds.clear();
      } else {
        _selectedIds
          ..clear()
          ..addAll(items.map((item) => item.id));
      }
    });
  }

  bool _shouldShowPendingTransferBanner(VaultStore store) {
    if (!store.hasPendingTransfers) return false;
    if (store.isDecoyMode) {
      if (store.pendingTransfers.isNotEmpty) return true;
      return store.pendingJournalEntries.any(
        (entry) => entry.mode == VaultMode.decoy,
      );
    }
    return true;
  }

  Future<void> _resumePendingTransfers(
    VaultStore store,
    AdaptivePhotoTheme theme,
  ) async {
    if (_actionBusy || _resumingTransfers) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() => _resumingTransfers = true);
    try {
      await store.resumePendingTransfersIfUnlocked(
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
      );
      if (!mounted) return;
      if (!_shouldShowPendingTransferBanner(store)) {
        V3HapticsBridge.trigger('sparkle_charge');
        GlassToast.show(
          context,
          '未完成的迁移已继续处理完成',
          theme: theme,
          icon: Icons.check_circle_outline_rounded,
        );
      } else {
        GlassToast.show(
          context,
          '迁移尚在处理，将在重新解锁或重启后自动完成',
          theme: theme,
          icon: Icons.schedule_rounded,
        );
      }
    } on VaultException catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        DiagnosticLogService.describeStructuredError(error.code),
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '继续处理迁移失败，请稍后重试',
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _resumingTransfers = false);
      }
    }
  }

  Widget _buildPendingTransferBanner(
    VaultStore store,
    AdaptivePhotoTheme theme,
  ) {
    final radius = theme.pack.photoRadius.clamp(10.0, 16.0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 2, 0, 8),
      child: Semantics(
        button: true,
        label: '有未完成的迁移正在处理，点击继续',
        child: SpringPressable(
          key: const Key('vault_pending_transfer_banner'),
          onTap: (_actionBusy || _resumingTransfers)
              ? null
              : () => unawaited(_resumePendingTransfers(store, theme)),
          borderRadius: radius,
          rippleColor: theme.accent,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              color: theme.accentSoft,
              border: Border.all(
                color: theme.accent.withValues(alpha: 0.34),
                width: theme.cardBorderWidth,
              ),
            ),
            child: Row(
              children: <Widget>[
                if (_resumingTransfers)
                  SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: theme.accent,
                    ),
                  )
                else
                  Icon(
                    Icons.sync_rounded,
                    size: 16,
                    color: theme.accent,
                  ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '有未完成的迁移正在处理，点击继续',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textPrimary,
                      fontSize: 12.2,
                      fontWeight: FontWeight.w500,
                      height: 1.35,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 16,
                  color: theme.accent,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _restoreSelected(
    VaultStore store,
    AdaptivePhotoTheme theme,
    List<VaultPhotoItem> visibleItems,
  ) async {
    if (_actionBusy || _selectedIds.isEmpty) return;
    final visibleIds = visibleItems.map((e) => e.id).toSet();
    final targetIds = _selectedIds
        .where(visibleIds.contains)
        .toList(growable: false);
    if (targetIds.isEmpty) return;
    setState(() => _actionBusy = true);
    try {
      final result = await store.restorePhotosFromVaultDetailed(
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
        vaultItemIds: targetIds,
      );
      if (!mounted) return;
      if (result.isCompleted) {
        V3HapticsBridge.trigger('sparkle_charge');
        setState(() {
          _isSelecting = false;
          _selectedIds.clear();
        });
        final msg = result.count > 1
            ? '已将 ${result.count} 张照片移出并还原至公开相册'
            : '已移出并还原至公开相册';
        GlassToast.show(
          context,
          msg,
          theme: theme,
          icon: Icons.unarchive_outlined,
        );
      } else if (result.isInProgress) {
        V3HapticsBridge.trigger('glass_switch');
        setState(() {
          _isSelecting = false;
          _selectedIds.clear();
        });
        GlassToast.show(
          context,
          '迁移尚在处理，将在重新解锁或重启后自动完成',
          theme: theme,
          icon: Icons.schedule_rounded,
        );
      } else {
        V3HapticsBridge.trigger('magnetic_snap');
        GlassToast.show(
          context,
          _describeVaultRestoreFailure(result),
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } on VaultException catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        DiagnosticLogService.describeStructuredError(error.code),
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '移出暗室失败，请稍后重试',
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _actionBusy = false);
      }
    }
  }

  Future<bool> _confirmPermanentDelete(
    AdaptivePhotoTheme theme,
    int count,
  ) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        key: const Key('vault_delete_confirm_dialog'),
        backgroundColor: theme.surfaceSecondary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(theme.cardRadius),
          side: BorderSide(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        title: Text(
          '永久销毁所选照片？',
          style: ThemeTypography.sectionHeadingStyle(
            color: theme.textPrimary,
            fontSize: 17,
          ),
        ),
        content: SingleChildScrollView(
          child: Text(
            '将永久销毁选中的 $count 张私密照片及其暗室记录，不会进入回收站且无法找回。',
            style: ThemeTypography.bodyStyle(
              color: theme.textSecondary,
              fontSize: 13.8,
              height: 1.5,
            ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: Text(
              '取消',
              style: ThemeTypography.bodyStyle(
                color: theme.textSecondary,
                fontSize: 14,
              ),
            ),
          ),
          TextButton(
            key: const Key('vault_delete_confirm_btn'),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: Text(
              '永久销毁',
              style: ThemeTypography.bodyStyle(
                color: theme.dangerColor,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    return result == true;
  }

  Future<void> _deleteSelected(
    VaultStore store,
    AdaptivePhotoTheme theme,
    List<VaultPhotoItem> visibleItems,
  ) async {
    if (_actionBusy || _selectedIds.isEmpty) return;
    final visibleIds = visibleItems.map((e) => e.id).toSet();
    final targetIds = _selectedIds
        .where(visibleIds.contains)
        .toList(growable: false);
    if (targetIds.isEmpty) return;
    final confirmed = await _confirmPermanentDelete(theme, targetIds.length);
    if (!confirmed || !mounted) return;

    setState(() => _actionBusy = true);
    try {
      final deletedCount = await store.deleteVaultItems(targetIds);
      if (!mounted) return;
      V3HapticsBridge.trigger('magnetic_snap');
      setState(() {
        _isSelecting = false;
        _selectedIds.clear();
      });
      GlassToast.show(
        context,
        '已永久销毁 $deletedCount 张私密照片',
        theme: theme,
        icon: Icons.delete_forever_outlined,
      );
    } on VaultException catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        DiagnosticLogService.describeStructuredError(error.code),
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '销毁照片失败，请稍后重试',
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _actionBusy = false);
      }
    }
  }

  Future<void> _openVaultViewer(VaultStore store, int initialIndex) async {
    if (_actionBusy || !store.isUnlocked) return;
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      PageRouteBuilder<void>(
        transitionDuration: AppMotion.reduceMotionOf(context)
            ? AppMotion.reducedMotionFade
            : const Duration(milliseconds: 240),
        reverseTransitionDuration: AppMotion.reduceMotionOf(context)
            ? AppMotion.reducedMotionFade
            : const Duration(milliseconds: 200),
        pageBuilder: (_, _, _) => _VaultPhotoViewerPage(
          vaultStore: store,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          initialIndex: initialIndex,
        ),
        transitionsBuilder: (_, animation, _, child) => FadeTransition(
          opacity: CurveTween(curve: Curves.easeOutCubic).animate(animation),
          child: child,
        ),
      ),
    );
  }

  Future<void> _enableBiometricFromQuickPrompt(
    VaultStore store,
    AdaptivePhotoTheme theme,
  ) async {
    if (_enablingBiometricPrompt) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() => _enablingBiometricPrompt = true);
    try {
      final status = await store.setBiometricEnabled(true);
      if (!mounted) return;
      setState(() {
        _enablingBiometricPrompt = false;
        if (status.biometricEnabled) {
          _dismissedBiometricPrompt = true;
        }
      });
      if (status.biometricEnabled) {
        V3HapticsBridge.trigger('glass_switch');
        GlassToast.show(
          context,
          '已开启指纹 / 面容快速解锁',
          theme: theme,
          icon: Icons.fingerprint_rounded,
        );
      }
    } on VaultException catch (error) {
      if (!mounted) return;
      setState(() => _enablingBiometricPrompt = false);
      if (!error.isBiometricCancelled) {
        GlassToast.show(
          context,
          DiagnosticLogService.describeStructuredError(error.code),
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _enablingBiometricPrompt = false);
    }
  }

  Widget _buildBiometricQuickPromptCard(
    VaultStore store,
    AdaptivePhotoTheme theme,
  ) {
    final pack = theme.pack;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: OpticalSurfaceCard(
        key: const Key('vault_biometric_quick_prompt_card'),
        theme: theme,
        color: theme.cardSurfaceBg,
        borderRadius: math.min(18.0, pack.cardRadius),
        compact: true,
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
        child: Row(
          children: <Widget>[
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: theme.accentSoft,
              ),
              child: Icon(
                Icons.fingerprint_rounded,
                size: 18,
                color: theme.accent,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    '开启指纹 / 面容快速解锁',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 13.2,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  Text(
                    '下次进入暗室一碰即开，免输密码',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 11.4,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            SpringPressable(
              key: const Key('vault_biometric_quick_enable_btn'),
              onTap: _enablingBiometricPrompt
                  ? null
                  : () => unawaited(
                      _enableBiometricFromQuickPrompt(store, theme),
                    ),
              borderRadius: 999,
              rippleColor: theme.accent,
              child: Container(
                constraints: const BoxConstraints(minHeight: 34),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: theme.controlActiveBg,
                ),
                alignment: Alignment.center,
                child: Text(
                  _enablingBiometricPrompt ? '开启中…' : '开启',
                  style: ThemeTypography.metaStyle(
                    color: theme.controlActiveFg,
                    fontSize: 11.8,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            Semantics(
              button: true,
              label: '暂不开启指纹解锁',
              child: SpringPressable(
                key: const Key('vault_biometric_quick_skip_btn'),
                onTap: _enablingBiometricPrompt
                    ? null
                    : () => setState(() => _dismissedBiometricPrompt = true),
                borderRadius: 999,
                rippleColor: theme.accent,
                child: SizedBox(
                  width: 34,
                  height: 34,
                  child: Center(
                    child: Icon(
                      Icons.close_rounded,
                      size: 16,
                      color: theme.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildIconCircleButton({
    required Key buttonKey,
    required IconData icon,
    required String semanticLabel,
    required AdaptivePhotoTheme theme,
    required VoidCallback? onTap,
    bool highlight = false,
    double hitSize = 44.0,
  }) {
    return Tooltip(
      message: semanticLabel,
      child: Semantics(
        button: true,
        label: semanticLabel,
        child: SpringPressable(
          key: buttonKey,
          onTap: onTap,
          borderRadius: 999,
          rippleColor: theme.accent,
          child: SizedBox(
            width: hitSize,
            height: hitSize,
            child: Center(
              child: Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: highlight ? theme.accentSoft : theme.cardSurfaceBg,
                  border: Border.all(
                    color: highlight
                        ? theme.accent.withValues(alpha: 0.4)
                        : theme.cardBorderColor,
                    width: theme.cardBorderWidth,
                  ),
                ),
                child: Icon(
                  icon,
                  size: 18,
                  color: highlight ? theme.accent : theme.textPrimary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar(
    VaultStore store,
    AdaptivePhotoTheme theme,
    List<VaultPhotoItem> items,
  ) {
    final pack = theme.pack;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 52.0),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: <Widget>[
            // 多选取消按钮与 GalleryBackButton 统一 48×48dp 热区，杜绝切换多选时整页下跳 10dp。
            if (_isSelecting)
              _buildIconCircleButton(
                buttonKey: const Key('vault_home_cancel_select_btn'),
                icon: Icons.close_rounded,
                semanticLabel: '取消多选',
                theme: theme,
                hitSize: 48.0,
                onTap: _actionBusy ? null : _exitSelection,
              )
            else
              GalleryBackButton(
                key: const Key('vault_home_back_btn'),
                theme: theme,
                enabled: !_actionBusy,
                onTap: () {
                  if (ModalRoute.of(context)?.isCurrent != true) return;
                  Navigator.of(context).maybePop();
                },
              ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                _isSelecting ? '已选 ${_selectedIds.length} 项' : '隐私暗室',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.sectionHeadingStyle(
                  color: theme.textPrimary,
                  fontSize: 18,
                  letterSpacing: pack.titleLetterSpacing * 0.75,
                ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
              ),
            ),
            const SizedBox(width: 4),
            if (_isSelecting) ...<Widget>[
              Builder(
                builder: (_) {
                  final bool allSelected =
                      items.isNotEmpty &&
                      items.every((item) => _selectedIds.contains(item.id));
                  return _buildIconCircleButton(
                    buttonKey: const Key('vault_home_select_all_btn'),
                    icon: allSelected
                        ? Icons.deselect_rounded
                        : Icons.select_all_rounded,
                    semanticLabel: allSelected ? '取消全选' : '全选',
                    theme: theme,
                    highlight: allSelected,
                    onTap: (_actionBusy || items.isEmpty)
                        ? null
                        : () => _toggleSelectAll(items),
                  );
                },
              ),
              const SizedBox(width: 2),
            ] else ...<Widget>[
              if (items.isNotEmpty) ...<Widget>[
                _buildIconCircleButton(
                  buttonKey: const Key('vault_home_select_btn'),
                  icon: Icons.checklist_rounded,
                  semanticLabel: '多选管理',
                  theme: theme,
                  onTap: _actionBusy ? null : _enterSelection,
                ),
                const SizedBox(width: 2),
              ],
              _buildIconCircleButton(
                buttonKey: const Key('vault_home_settings_btn'),
                icon: Icons.tune_rounded,
                semanticLabel: '暗室安全设置',
                theme: theme,
                onTap: _actionBusy ? null : () => _openSettings(store, theme),
              ),
              const SizedBox(width: 2),
            ],
            _buildIconCircleButton(
              buttonKey: const Key('vault_home_lock_btn'),
              icon: Icons.lock_rounded,
              semanticLabel: '立即上锁',
              theme: theme,
              highlight: true,
              onTap: _actionBusy ? null : () => _handleLockNow(store),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSummaryStrip(
    VaultStore store,
    AdaptivePhotoTheme theme,
    List<VaultPhotoItem> items,
  ) {
    final motionCount = items
        .where(
          (item) =>
              item.isLivePhoto || item.hasMotionVideo || item.isAnimatedImage,
        )
        .length;
    final summaryText = motionCount > 0
        ? '共 ${items.length} 帧私密回忆 · 含 $motionCount 帧动态'
        : '共 ${items.length} 帧私密回忆';

    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 10),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          Text(
            summaryText,
            style: ThemeTypography.metaStyle(
              color: theme.textSecondary,
              fontSize: 12.2,
            ),
          ),
          if (store.screenSecureEnabled)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: theme.accentSoft,
                border: Border.all(
                  color: theme.accent.withValues(alpha: 0.28),
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.verified_user_outlined,
                    size: 12,
                    color: theme.accent,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '防截屏已开启',
                    style: ThemeTypography.metaStyle(
                      color: theme.accent,
                      fontSize: 10.8,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(VaultStore store, AdaptivePhotoTheme theme) {
    final pack = theme.pack;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 440 || constraints.maxWidth <= 350;
        return SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(
            compact ? 16 : 24,
            compact ? 12 : 28,
            compact ? 16 : 24,
            24,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: math.max(0.0, constraints.maxHeight - 40.0),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 380),
                child: OpticalSurfaceCard(
                  key: const Key('vault_home_empty_state'),
                  theme: theme,
                  borderRadius: pack.cardRadius,
                  color: theme.cardSurfaceBg,
                  padding: EdgeInsets.all(compact ? 18 : 26),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Center(
                        child: Container(
                          width: compact ? 48 : 58,
                          height: compact ? 48 : 58,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: theme.accentSoft,
                            border: Border.all(
                              color: theme.accent.withValues(alpha: 0.3),
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Icon(
                            Icons.photo_library_outlined,
                            size: compact ? 22 : 26,
                            color: theme.accent,
                          ),
                        ),
                      ),
                      SizedBox(height: compact ? 12 : 16),
                      Text(
                        '暗室里还没有私密回忆',
                        textAlign: TextAlign.center,
                        style: ThemeTypography.sectionHeadingStyle(
                          color: theme.textPrimary,
                          fontSize: compact ? 16.5 : 18,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '可在任意相册内页或时间流多选中，将私密回忆安全移入暗室。所有内容均在本地分块加密保存，离开应用后自动重锁。',
                        textAlign: TextAlign.center,
                        style: ThemeTypography.bodyStyle(
                          color: theme.textSecondary,
                          fontSize: compact ? 13 : 13.8,
                          height: 1.55,
                        ),
                      ),
                      SizedBox(height: compact ? 16 : 20),
                      Semantics(
                        button: true,
                        label: '密码与安全设置',
                        child: SpringPressable(
                          key: const Key('vault_empty_settings_btn'),
                          onTap: () => _openSettings(store, theme),
                          borderRadius: pack.photoRadius.clamp(10.0, 18.0),
                          rippleColor: theme.accent,
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 44),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(
                                pack.photoRadius.clamp(10.0, 18.0),
                              ),
                              color: theme.surfaceSecondary,
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: theme.cardBorderWidth,
                              ),
                            ),
                            child: Center(
                              child: Text(
                                '密码与安全设置',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.bodyStyle(
                                  color: theme.textPrimary,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w500,
                                  height: 1.2,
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
        );
      },
    );
  }

  Widget _buildGridTile(
    VaultStore store,
    AdaptivePhotoTheme theme,
    VaultPhotoItem item,
    int index,
  ) {
    final isSelected = _selectedIds.contains(item.id);
    final isHearted = item.isHearted || item.extraHearts > 0;
    final hasVoice = store.hasVoiceNote(item.id);
    final isLive = item.isLivePhoto || item.hasMotionVideo;
    final isAnimated = !isLive && item.isAnimatedImage;

    final provider = store.imageProviderFor(
      item,
      maxDimension: 520,
      allowAnimated: false,
    );

    return GestureDetector(
      key: Key('vault_grid_item_${item.id}'),
      onLongPress: _actionBusy
          ? null
          : () {
              if (!_isSelecting) {
                _enterSelection(initialItemId: item.id);
              } else {
                _toggleSelection(item.id);
              }
            },
      child: SpringPressable(
        onTap: _actionBusy
            ? null
            : () {
                if (_isSelecting) {
                  _toggleSelection(item.id);
                } else {
                  unawaited(_openVaultViewer(store, index));
                }
              },
        borderRadius: 16,
        rippleColor: theme.accent,
        child: Align(
          alignment: Alignment.topCenter,
          child: FramedPhotoShell(
            theme: theme,
            compact: true,
            child: AspectRatio(
              aspectRatio: 1.0,
              child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                DecoratedBox(
                  decoration: BoxDecoration(color: theme.surfaceSecondary),
                  child: Image(
                    image: provider,
                    fit: BoxFit.cover,
                    gaplessPlayback: false,
                    frameBuilder: (context, child, frame, wasSync) {
                      if (wasSync || frame != null) return child;
                      return Center(
                        child: Icon(
                          Icons.lock_outline_rounded,
                          size: 18,
                          color: theme.textSecondary.withValues(alpha: 0.45),
                        ),
                      );
                    },
                    errorBuilder: (context, _, _) => Center(
                      child: Icon(
                        Icons.broken_image_outlined,
                        size: 20,
                        color: theme.textSecondary.withValues(alpha: 0.6),
                      ),
                    ),
                  ),
                ),
                if (isLive || isAnimated)
                  Positioned(
                    top: 6,
                    left: 6,
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.controlActiveBg.withValues(alpha: 0.78),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              isLive
                                  ? Icons.motion_photos_on_rounded
                                  : Icons.gif_rounded,
                              size: 11,
                              color: theme.controlActiveFg,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              isLive ? 'LIVE' : '动图',
                              style: ThemeTypography.metaStyle(
                                color: theme.controlActiveFg,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (isHearted)
                  Positioned(
                    bottom: 6,
                    left: 6,
                    child: IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.all(4.5),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: theme.glassFillElevated.withValues(alpha: 0.92),
                          border: Border.all(
                            color: theme.accent.withValues(alpha: 0.35),
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Icon(
                          Icons.favorite_rounded,
                          size: 12,
                          color: theme.accent,
                        ),
                      ),
                    ),
                  ),
                if (hasVoice)
                  Positioned(
                    bottom: 6,
                    right: 6,
                    child: IgnorePointer(
                      child: Container(
                        key: Key('vault_grid_voice_badge_${item.id}'),
                        padding: const EdgeInsets.all(4.5),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: theme.glassFillElevated.withValues(alpha: 0.92),
                          border: Border.all(
                            color: theme.accent.withValues(alpha: 0.35),
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Icon(
                          Icons.graphic_eq_rounded,
                          size: 12,
                          color: theme.accent,
                        ),
                      ),
                    ),
                  ),
                if (_isSelecting)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: isSelected
                              ? theme.accent.withValues(alpha: 0.18)
                              : Colors.transparent,
                          border: isSelected
                              ? Border.all(color: theme.accent, width: 2.0)
                              : null,
                        ),
                      ),
                    ),
                  ),
                if (_isSelecting)
                  Positioned(
                    top: 6,
                    right: 6,
                    child: IgnorePointer(
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isSelected
                              ? theme.accent
                              : theme.glassFillElevated.withValues(alpha: 0.88),
                          border: Border.all(
                            color: isSelected
                                ? theme.accent
                                : theme.textSecondary.withValues(alpha: 0.5),
                            width: 1.4,
                          ),
                        ),
                        child: isSelected
                            ? Icon(
                                Icons.check_rounded,
                                size: 14,
                                color: theme.onAccent,
                              )
                            : null,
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

  Widget _buildSelectionBottomBar(
    VaultStore store,
    AdaptivePhotoTheme theme,
    List<VaultPhotoItem> visibleItems,
  ) {
    final pack = theme.pack;
    final visibleIds = visibleItems.map((e) => e.id).toSet();
    final hasSelection =
        _selectedIds.any(visibleIds.contains) && !_actionBusy;
    final radius = pack.photoRadius.clamp(12.0, 20.0);

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: Container(
          key: const Key('vault_selection_bottom_bar'),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(pack.cardRadius),
            color: theme.glassFillElevated,
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: theme.subtleShadowColor,
                blurRadius: 20,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Semantics(
                  button: true,
                  enabled: hasSelection,
                  label: '移出暗室还原',
                  child: SpringPressable(
                    key: const Key('vault_restore_btn'),
                    onTap: hasSelection
                        ? () => unawaited(
                              _restoreSelected(store, theme, visibleItems),
                            )
                        : null,
                    borderRadius: radius,
                    rippleColor: theme.accent,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(radius),
                        color: hasSelection
                            ? theme.controlActiveBg
                            : theme.surfaceSecondary,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          Icon(
                            Icons.unarchive_outlined,
                            size: 16,
                            color: hasSelection
                                ? theme.controlActiveFg
                                : theme.textSecondary.withValues(alpha: 0.5),
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              '移出还原',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.bodyStyle(
                                color: hasSelection
                                    ? theme.controlActiveFg
                                    : theme.textSecondary.withValues(
                                        alpha: 0.5,
                                      ),
                                fontSize: 13.2,
                                fontWeight: FontWeight.w500,
                                height: 1.2,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Semantics(
                  button: true,
                  enabled: hasSelection,
                  label: '永久销毁',
                  child: SpringPressable(
                    key: const Key('vault_delete_btn'),
                    onTap: hasSelection
                        ? () => unawaited(
                              _deleteSelected(store, theme, visibleItems),
                            )
                        : null,
                    borderRadius: radius,
                    rippleColor: theme.dangerColor,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(radius),
                        color: hasSelection
                            ? theme.dangerColor.withValues(
                                alpha: theme.isLight ? 0.12 : 0.22,
                              )
                            : theme.surfaceSecondary,
                        border: Border.all(
                          color: hasSelection
                              ? theme.dangerColor.withValues(alpha: 0.4)
                              : theme.cardBorderColor,
                          width: theme.cardBorderWidth,
                        ),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          Icon(
                            Icons.delete_forever_outlined,
                            size: 16,
                            color: hasSelection
                                ? theme.dangerColor
                                : theme.textSecondary.withValues(alpha: 0.5),
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              '永久销毁',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.bodyStyle(
                                color: hasSelection
                                    ? theme.dangerColor
                                    : theme.textSecondary.withValues(
                                        alpha: 0.5,
                                      ),
                                fontSize: 13.2,
                                fontWeight: FontWeight.w500,
                                height: 1.2,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = _currentTheme();
    final store = _boundVaultStore;

    // 锁定瞬间当帧零明文输出，防止切后台或退场残留任何私密画面。
    if (store == null || !store.isUnlocked) {
      return Scaffold(
        key: const Key('vault_home_locked_shield'),
        backgroundColor: theme.canvasBase,
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            SurfaceTextureLayer(theme: theme),
            Center(
              child: Icon(
                Icons.lock_outline_rounded,
                size: 32,
                color: theme.textSecondary.withValues(alpha: 0.5),
              ),
            ),
          ],
        ),
      );
    }

    final items = store.items;
    final windowSpec = AppWindowSpec.of(context);
    final mediaPadding = MediaQuery.paddingOf(context);
    final screenWidth = windowSpec.width;
    final bool isTabletLandscape = windowSpec.useLeftNavRail;
    final bool isTabletPortrait =
        windowSpec.isTabletDevice && !isTabletLandscape;
    bool isMotionVaultItem(VaultPhotoItem item) =>
        item.isLivePhoto || item.hasMotionVideo || item.isAnimatedImage;
    final int motionCount = items.where(isMotionVaultItem).length;
    final int stillCount = items.length - motionCount;
    final List<VaultPhotoItem> visibleItems =
        (isTabletLandscape || isTabletPortrait)
        ? switch (_mediaFilter) {
            _VaultMediaFilter.all => items,
            _VaultMediaFilter.photos =>
              items.where((e) => !isMotionVaultItem(e)).toList(growable: false),
            _VaultMediaFilter.motion =>
              items.where(isMotionVaultItem).toList(growable: false),
          }
        : items;
    final Map<String, int> itemIndexById = <String, int>{
      for (var i = 0; i < items.length; i++) items[i].id: i,
    };
    final double gridAvailW = isTabletLandscape
        ? math.max(240.0, screenWidth - mediaPadding.horizontal - 276.0 - 28.0)
        : (isTabletPortrait
              ? math.max(
                  240.0,
                  math.min(screenWidth - mediaPadding.horizontal, 760.0) - 24.0,
                )
              : math.max(120.0, screenWidth - mediaPadding.horizontal - 24.0));

    final bool showBiometricPrompt =
        widget.promptBiometricAfterSetup &&
        !_dismissedBiometricPrompt &&
        store.isPrimaryMode &&
        store.biometricAvailable &&
        !store.biometricEnabled;
    final double stageHPad = windowSpec.isPhoneLayout
        ? 12.0
        : windowSpec.horizontalPadding;

    Widget buildVaultGridArea(List<VaultPhotoItem> list) {
      if (items.isEmpty) {
        return _buildEmptyState(store, theme);
      }
      if (list.isEmpty) {
        return Center(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            padding: EdgeInsets.all(windowSpec.isCompactHeight ? 12 : 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: OpticalSurfaceCard(
                theme: theme,
                color: theme.cardSurfaceBg,
                borderRadius: theme.pack.cardRadius,
                padding: EdgeInsets.all(windowSpec.isCompactHeight ? 16 : 22),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      _mediaFilter == _VaultMediaFilter.motion
                          ? Icons.motion_photos_on_rounded
                          : Icons.image_outlined,
                      size: windowSpec.isCompactHeight ? 24 : 28,
                      color: theme.textSecondary,
                    ),
                    SizedBox(height: windowSpec.isCompactHeight ? 8 : 10),
                    Text(
                      _mediaFilter == _VaultMediaFilter.motion
                          ? '暗室中暂无实况与动态照片'
                          : '暗室中暂无静帧相片',
                      textAlign: TextAlign.center,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: theme.textPrimary,
                        fontSize: 15,
                      ),
                    ),
                    SizedBox(height: windowSpec.isCompactHeight ? 10 : 14),
                    Semantics(
                      button: true,
                      enabled: !_actionBusy,
                      label: '查看全部私密回忆',
                      child: SpringPressable(
                        onTap: _actionBusy
                            ? null
                            : () => _setMediaFilter(_VaultMediaFilter.all),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 44),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 10,
                          ),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.controlActiveBg,
                          ),
                          child: Text(
                            '查看全部私密回忆',
                            style: ThemeTypography.metaStyle(
                              color: theme.controlActiveFg,
                              fontSize: 12.2,
                              fontWeight: FontWeight.w600,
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
        );
      }
      return LayoutBuilder(
        builder: (context, gridConstraints) {
          final double availW = gridConstraints.maxWidth.isFinite &&
                  gridConstraints.maxWidth > 0
              ? gridConstraints.maxWidth
              : gridAvailW;
          final int dynamicCols = isTabletLandscape
              ? windowSpec.gridColumnsForWidth(
                  availW,
                  targetTileWidth: 196.0,
                  minCols: 3,
                  maxCols: 6,
                )
              : (isTabletPortrait
                    ? windowSpec.gridColumnsForWidth(
                        availW,
                        targetTileWidth: 172.0,
                        minCols: 3,
                        maxCols: 5,
                      )
                    : (windowSpec.isPhoneLandscape
                          ? windowSpec.gridColumnsForWidth(
                              availW,
                              targetTileWidth: 152.0,
                              minCols: 4,
                              maxCols: 6,
                            )
                          : windowSpec.gridColumnsForWidth(
                              availW,
                              targetTileWidth: 126.0,
                              minCols: 2,
                              maxCols: 3,
                            )));
          return KeyedSubtree(
            key: const Key('vault_home_grid'),
            child: GridView.builder(
              key: const PageStorageKey<String>('vault_home_grid_scroll'),
              physics: const BouncingScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                0,
                isTabletLandscape ? 8 : 2,
                0,
                _isSelecting ? 16 : MediaQuery.paddingOf(context).bottom + 20,
              ),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: dynamicCols,
                crossAxisSpacing: isTabletLandscape ? 10 : 8,
                mainAxisSpacing: isTabletLandscape ? 10 : 8,
                childAspectRatio: 0.99,
              ),
              itemCount: list.length,
              itemBuilder: (context, index) {
                final item = list[index];
                final int realIndex = itemIndexById[item.id] ?? index;
                return _buildGridTile(
                  store,
                  theme,
                  item,
                  realIndex,
                );
              },
            ),
          );
        },
      );
    }

    Widget buildTabletPortraitFilterStrip() {
      Widget pill({
        required Key key,
        required _VaultMediaFilter filter,
        required String label,
        required int count,
      }) {
        final bool active = _mediaFilter == filter;
        return Semantics(
          button: true,
          enabled: !_actionBusy,
          selected: active,
          label: '$label（$count）',
          child: SpringPressable(
            key: key,
            onTap: _actionBusy ? null : () => _setMediaFilter(filter),
            borderRadius: 999,
            rippleColor: theme.accent,
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: active ? theme.controlActiveBg : theme.cardSurfaceBg,
                border: Border.all(
                  color: active ? theme.controlActiveBg : theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Text(
                '$label $count',
                maxLines: 1,
                softWrap: false,
                style: ThemeTypography.metaStyle(
                  color: active ? theme.controlActiveFg : theme.textPrimary,
                  fontSize: 12,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
              ),
            ),
          ),
        );
      }

      return Padding(
        key: const Key('vault_tablet_portrait_filter_bar'),
        padding: const EdgeInsets.only(bottom: 10),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          child: Row(
            children: <Widget>[
              pill(
                key: const Key('vault_filter_all'),
                filter: _VaultMediaFilter.all,
                label: '全部',
                count: items.length,
              ),
              const SizedBox(width: 8),
              pill(
                key: const Key('vault_filter_photos'),
                filter: _VaultMediaFilter.photos,
                label: '静帧',
                count: stillCount,
              ),
              const SizedBox(width: 8),
              pill(
                key: const Key('vault_filter_motion'),
                filter: _VaultMediaFilter.motion,
                label: '实况动态',
                count: motionCount,
              ),
            ],
          ),
        ),
      );
    }

    Widget buildTabletSideRail() {
      Widget filterRow({
        required Key key,
        required _VaultMediaFilter filter,
        required IconData icon,
        required String label,
        required int count,
      }) {
        final bool active = _mediaFilter == filter;
        return Semantics(
          button: true,
          enabled: !_actionBusy,
          selected: active,
          label: '$label（$count）',
          child: GestureDetector(
            key: key,
            behavior: HitTestBehavior.opaque,
            onTap: _actionBusy ? null : () => _setMediaFilter(filter),
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                color: active ? theme.accentSoft : Colors.transparent,
                border: Border.all(
                  color: active
                      ? theme.accent.withValues(alpha: 0.32)
                      : Colors.transparent,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    icon,
                    size: 16,
                    color: active ? theme.accent : theme.textSecondary,
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: active ? theme.textPrimary : theme.textSecondary,
                        fontSize: 12.8,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ),
                  Text(
                    '$count',
                    style: ThemeTypography.monoMetaStyle(
                      color: active ? theme.accent : theme.textSecondary,
                      fontSize: 11.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }

      // 顶对齐自适应内容高度，杜绝左栏垂直拉伸造成 550dp 空洞。
      return Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            0,
            8,
            16,
            MediaQuery.paddingOf(context).bottom + 16,
          ),
          child: SizedBox(
            width: 248.0,
            child: OpticalSurfaceCard(
              key: const Key('vault_tablet_floating_side_card'),
              theme: theme,
              color: theme.cardSurfaceBg,
              borderRadius: 22,
              elevation: 0.85,
              padding: EdgeInsets.zero,
              child: SingleChildScrollView(
                key: const PageStorageKey<String>(
                  'vault_tablet_side_rail_scroll',
                ),
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Container(
                      padding: const EdgeInsets.all(13),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(16),
                        color: theme.surfaceSecondary,
                        border: Border.all(
                          color: theme.cardBorderColor,
                          width: theme.cardBorderWidth,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Icon(
                                Icons.verified_user_outlined,
                                size: 15,
                                color: theme.accent,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  store.screenSecureEnabled
                                      ? '防截屏与本地加密已开启'
                                      : '本地加密隔离中',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.accent,
                                    fontSize: 11.2,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '离开应用或息屏自动上锁，保护你的私密回忆。',
                            style: ThemeTypography.metaStyle(
                              color: theme.textSecondary,
                              fontSize: 11.4,
                              height: 1.45,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    filterRow(
                      key: const Key('vault_filter_all'),
                      filter: _VaultMediaFilter.all,
                      icon: Icons.photo_library_outlined,
                      label: '全部私密回忆',
                      count: items.length,
                    ),
                    const SizedBox(height: 6),
                    filterRow(
                      key: const Key('vault_filter_photos'),
                      filter: _VaultMediaFilter.photos,
                      icon: Icons.image_outlined,
                      label: '静帧相片',
                      count: stillCount,
                    ),
                    const SizedBox(height: 6),
                    filterRow(
                      key: const Key('vault_filter_motion'),
                      filter: _VaultMediaFilter.motion,
                      icon: Icons.motion_photos_on_rounded,
                      label: '实况与动态',
                      count: motionCount,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarBrightness: theme.isLight
            ? Brightness.light
            : Brightness.dark,
        statusBarIconBrightness: theme.statusBarIconBrightness,
        systemNavigationBarColor: theme.canvasBase,
        systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
      ),
      child: Scaffold(
        key: const Key('vault_home_page'),
        backgroundColor: theme.canvasBase,
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            SurfaceTextureLayer(theme: theme),
            SafeArea(
              bottom: false,
              child: AppResponsiveStage(
                spec: windowSpec,
                horizontalPadding: stageHPad,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _buildTopBar(store, theme, visibleItems),
                    if (_actionBusy)
                      LinearProgressIndicator(
                        minHeight: 2,
                        color: theme.accent,
                        backgroundColor: theme.surfaceSecondary,
                      ),
                    if (showBiometricPrompt)
                      _buildBiometricQuickPromptCard(store, theme),
                    if (_shouldShowPendingTransferBanner(store))
                      _buildPendingTransferBanner(store, theme),
                    if (!isTabletLandscape && items.isNotEmpty)
                      _buildSummaryStrip(store, theme, items),
                    Expanded(
                      child: (isTabletLandscape && items.isNotEmpty)
                          ? Row(
                              key: const Key('vault_tablet_landscape_split'),
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                buildTabletSideRail(),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: <Widget>[
                                      Expanded(
                                        child: buildVaultGridArea(visibleItems),
                                      ),
                                      if (_isSelecting)
                                        Center(
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                              maxWidth: 560.0,
                                            ),
                                            child: _buildSelectionBottomBar(
                                              store,
                                              theme,
                                              visibleItems,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            )
                          : (isTabletPortrait
                              ? Column(
                                  key: const Key('vault_tablet_portrait_stage'),
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: <Widget>[
                                    if (items.isNotEmpty)
                                      buildTabletPortraitFilterStrip(),
                                    Expanded(
                                      child: buildVaultGridArea(visibleItems),
                                    ),
                                  ],
                                )
                              : buildVaultGridArea(visibleItems)),
                    ),
                    if ((!isTabletLandscape || items.isEmpty) && _isSelecting)
                      Center(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth:
                                (isTabletPortrait ||
                                        windowSpec.isPhoneLandscape)
                                    ? 560.0
                                    : double.infinity,
                          ),
                          child: _buildSelectionBottomBar(
                            store,
                            theme,
                            visibleItems,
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
    );
  }
}

/// 暗室纯内存全屏私密看图器：
/// - 消费暗房主题 [GalleryThemePack.eveningCinema]，严禁硬编码颜色与全屏模糊；
/// - 图片经 [VaultDecryptedImageProvider] 纯内存渲染，支持双指/双击缩放；
/// - 实况照片经 [VaultService.openVaultVideo] + `Texture(textureId: ...)` 零明文流式播放；
/// - 监听 [VaultStore]，切后台自动重锁瞬间清空明文帧并立即退出。
class _VaultPhotoViewerPage extends StatefulWidget {
  const _VaultPhotoViewerPage({
    required this.vaultStore,
    required this.libraryStore,
    required this.interactionStore,
    required this.initialIndex,
  });

  final VaultStore vaultStore;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final int initialIndex;

  @override
  State<_VaultPhotoViewerPage> createState() => _VaultPhotoViewerPageState();
}

class _VaultPhotoViewerPageState extends State<_VaultPhotoViewerPage>
    with WidgetsBindingObserver {
  late final PageController _pageController;
  final Map<String, TransformationController> _zoomControllers =
      <String, TransformationController>{};
  final ValueNotifier<bool> _isCurrentVoicePlayingNotifier =
      ValueNotifier<bool>(false);

  late int _currentIndex;
  bool _isZoomed = false;
  bool _showChrome = true;
  bool _isPureModeImmersive = false;
  bool _busy = false;
  bool _didPop = false;
  bool _scheduledAutoPop = false;
  bool _vaultVoiceRequested = false;
  bool _isLongPressPlayingVoice = false;

  // 实况零明文流式播放会话状态
  VaultVideoSession? _videoSession;
  String? _videoItemId;
  bool _videoLoading = false;
  bool _videoPlaying = false;
  bool _videoMuted = true;
  int _videoGeneration = 0;

  AdaptivePhotoTheme get _darkroomTheme {
    final effective = widget.libraryStore.effectiveGalleryTheme();
    final darkroomId = effective == GalleryThemeId.graphiteSlate
        ? GalleryThemeId.graphiteSlate
        : GalleryThemeId.eveningCinema;
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: darkroomId,
      ambientTintEnabled: false,
    );
  }

  String _voiceTargetKeyFor(String vaultItemId) => 'vault_$vaultItemId';

  VaultPhotoItem? _currentItemOrNull() {
    final items = widget.vaultStore.items;
    if (items.isEmpty) return null;
    return items[_currentIndex.clamp(0, items.length - 1)];
  }

  @override
  void initState() {
    super.initState();
    final total = widget.vaultStore.items.length;
    _currentIndex = total > 0 ? widget.initialIndex.clamp(0, total - 1) : 0;
    _pageController = PageController(initialPage: _currentIndex);
    WidgetsBinding.instance.addObserver(this);
    widget.vaultStore.addListener(_onVaultChanged);
    widget.libraryStore.addListener(_onLibraryThemeChanged);
    VoiceNoteService.instance.playbackStateNotifier.addListener(
      _syncCurrentVoicePlaying,
    );
    _restoreSystemUi();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _stopVaultVoicePlayback();
      _disposeActiveVideo(syncOnly: true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.vaultStore.removeListener(_onVaultChanged);
    widget.libraryStore.removeListener(_onLibraryThemeChanged);
    VoiceNoteService.instance.playbackStateNotifier.removeListener(
      _syncCurrentVoicePlaying,
    );
    _stopVaultVoicePlayback();
    _disposeActiveVideo(syncOnly: true);
    _restoreSystemUi();
    _isCurrentVoicePlayingNotifier.dispose();
    _pageController.dispose();
    for (final ctrl in _zoomControllers.values) {
      ctrl.dispose();
    }
    _zoomControllers.clear();
    super.dispose();
  }

  void _onLibraryThemeChanged() {
    if (mounted) setState(() {});
  }

  void _setPureMode(bool pure) {
    final nextShowChrome = !pure;
    if (_showChrome != nextShowChrome) {
      setState(() => _showChrome = nextShowChrome);
    }
    _setSystemImmersive(pure);
  }

  void _setSystemImmersive(bool immersive) {
    if (_isPureModeImmersive == immersive) return;
    _isPureModeImmersive = immersive;
    try {
      SystemChrome.setEnabledSystemUIMode(
        immersive ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );
    } catch (_) {
      // 测试环境忽略
    }
  }

  void _restoreSystemUi() {
    _isPureModeImmersive = false;
    try {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } catch (_) {
      // 测试环境忽略
    }
  }

  void _syncCurrentVoicePlaying() {
    if (!mounted) return;
    final current = _currentItemOrNull();
    bool playing = false;
    if (current != null && widget.vaultStore.isUnlocked) {
      final note = widget.vaultStore.voiceNoteFor(current.id);
      if (note != null) {
        final pb = VoiceNoteService.instance.playbackStateNotifier.value;
        playing =
            pb.isPlaying &&
            pb.activeTargetKey == _voiceTargetKeyFor(current.id) &&
            pb.playingFileName == note.voiceFileName;
      }
    }
    if (_isCurrentVoicePlayingNotifier.value != playing) {
      _isCurrentVoicePlayingNotifier.value = playing;
    }
  }

  void _stopVaultVoicePlayback() {
    final service = VoiceNoteService.instance;
    final pbTarget = service.playbackStateNotifier.value.activeTargetKey;
    if (_vaultVoiceRequested ||
        pbTarget == null ||
        pbTarget.startsWith('vault_')) {
      unawaited(service.stopPlayback());
    }
    _vaultVoiceRequested = false;
    _isLongPressPlayingVoice = false;
    if (_isCurrentVoicePlayingNotifier.value) {
      _isCurrentVoicePlayingNotifier.value = false;
    }
  }

  Future<void> _toggleVaultVoice(
    VaultPhotoItem item, {
    bool forceStart = false,
  }) async {
    if (!widget.vaultStore.isUnlocked) return;
    final note = widget.vaultStore.voiceNoteFor(item.id);
    if (note == null) return;
    final service = VoiceNoteService.instance;
    final targetKey = _voiceTargetKeyFor(item.id);
    final pb = service.playbackStateNotifier.value;
    final bool isPlayingSelf =
        pb.isPlaying &&
        pb.activeTargetKey == targetKey &&
        pb.playingFileName == note.voiceFileName;
    if (isPlayingSelf && !forceStart) {
      _vaultVoiceRequested = false;
      await service.stopPlayback();
      _syncCurrentVoicePlaying();
      return;
    }
    if (_videoPlaying || _videoLoading) {
      _disposeActiveVideo();
    }
    _vaultVoiceRequested = true;
    await service.play(
      note,
      targetKey: targetKey,
      isVault: true,
      vaultId: item.id,
    );
    _syncCurrentVoicePlaying();
  }

  void _popViewerOnce() {
    if (_didPop || !mounted) return;
    final myRoute = ModalRoute.of(context);
    if (myRoute != null && !myRoute.isCurrent) return;
    final nav = Navigator.of(context);
    if (!nav.canPop()) return;
    _stopVaultVoicePlayback();
    _restoreSystemUi();
    _didPop = true;
    nav.pop();
  }

  void _schedulePopViewerOnce() {
    if (_didPop || _scheduledAutoPop || !mounted) return;
    _scheduledAutoPop = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduledAutoPop = false;
      _popViewerOnce();
    });
  }

  void _onVaultChanged() {
    if (!mounted) return;
    if (!widget.vaultStore.isUnlocked) {
      _stopVaultVoicePlayback();
      _restoreSystemUi();
      _disposeActiveVideo(syncOnly: true);
      setState(() {});
      // 外层 VaultHomePage 会通过 popUntil 统一收口退出；此处仅在独立栈顶时做单次兜底。
      _schedulePopViewerOnce();
      return;
    }
    final items = widget.vaultStore.items;
    if (items.isEmpty) {
      _stopVaultVoicePlayback();
      _restoreSystemUi();
      _disposeActiveVideo(syncOnly: true);
      // 若本页正在执行单张移出/销毁，由操作结束统一调用 _popViewerOnce()，杜绝双重 pop 踢出底层 VaultHomePage。
      if (!_busy) {
        _schedulePopViewerOnce();
      }
      return;
    }
    if (_currentIndex >= items.length) {
      _currentIndex = items.length - 1;
    }
    _syncCurrentVoicePlaying();
    setState(() {});
  }

  TransformationController _zoomControllerFor(String id) {
    return _zoomControllers.putIfAbsent(id, TransformationController.new);
  }

  void _resetZoomFor(String id) {
    final ctrl = _zoomControllers[id];
    if (ctrl != null) {
      ctrl.value = Matrix4.identity();
    }
    if (_isZoomed) {
      setState(() => _isZoomed = false);
    }
  }

  void _toggleDoubleTapZoom(String id) {
    final ctrl = _zoomControllerFor(id);
    final currentScale = ctrl.value.getMaxScaleOnAxis();
    if (currentScale > 1.08) {
      ctrl.value = Matrix4.identity();
      setState(() => _isZoomed = false);
    } else {
      ctrl.value = Matrix4.diagonal3Values(2.2, 2.2, 1.0);
      setState(() => _isZoomed = true);
    }
  }

  void _disposeActiveVideo({bool syncOnly = false}) {
    _videoGeneration++;
    final session = _videoSession;
    _videoSession = null;
    _videoItemId = null;
    _videoLoading = false;
    _videoPlaying = false;
    if (session != null) {
      unawaited(
        widget.vaultStore.service
            .disposeVaultVideo(session.textureId)
            .catchError((Object _) => false),
      );
    }
    if (!syncOnly && mounted) {
      setState(() {});
    }
  }

  Future<void> _toggleLiveVideo(VaultPhotoItem item) async {
    if (!item.hasMotionVideo || _videoLoading) return;
    V3HapticsBridge.trigger('light_tap');
    _stopVaultVoicePlayback();

    // 若当前已在播放此照片，切换暂停/继续
    if (_videoSession != null && _videoItemId == item.id) {
      final tid = _videoSession!.textureId;
      if (_videoPlaying) {
        await widget.vaultStore.service.pauseVaultVideo(tid);
        if (!mounted) return;
        setState(() => _videoPlaying = false);
      } else {
        await widget.vaultStore.service.playVaultVideo(tid);
        if (!mounted) return;
        setState(() => _videoPlaying = true);
      }
      return;
    }

    _disposeActiveVideo();
    final gen = ++_videoGeneration;
    setState(() {
      _videoLoading = true;
      _videoItemId = item.id;
    });
    try {
      final session = await widget.vaultStore.service.openVaultVideo(
        vaultFileName: item.vaultMotionFileName!,
        muted: _videoMuted,
        looping: true,
      );
      if (!mounted || gen != _videoGeneration || !widget.vaultStore.isUnlocked) {
        if (session != null) {
          unawaited(
            widget.vaultStore.service
                .disposeVaultVideo(session.textureId)
                .catchError((Object _) => false),
          );
        }
        return;
      }
      if (session == null) {
        setState(() {
          _videoLoading = false;
          _videoItemId = null;
        });
        GlassToast.show(
          context,
          '当前环境暂不支持流式播放实况视频',
          theme: _darkroomTheme,
          icon: Icons.videocam_off_outlined,
        );
        return;
      }
      final started = await widget.vaultStore.service.playVaultVideo(
        session.textureId,
      );
      if (!mounted || gen != _videoGeneration || !widget.vaultStore.isUnlocked) {
        unawaited(
          widget.vaultStore.service
              .disposeVaultVideo(session.textureId)
              .catchError((Object _) => false),
        );
        return;
      }
      setState(() {
        _videoSession = session;
        _videoItemId = item.id;
        _videoLoading = false;
        _videoPlaying = started;
      });
    } on VaultException catch (error) {
      if (!mounted || gen != _videoGeneration) return;
      setState(() {
        _videoLoading = false;
        _videoItemId = null;
      });
      GlassToast.show(
        context,
        DiagnosticLogService.describeStructuredError(error.code),
        theme: _darkroomTheme,
        icon: Icons.error_outline_rounded,
      );
    } catch (_) {
      if (!mounted || gen != _videoGeneration) return;
      setState(() {
        _videoLoading = false;
        _videoItemId = null;
      });
    }
  }

  Future<void> _toggleVideoMute() async {
    V3HapticsBridge.trigger('light_tap');
    final nextMuted = !_videoMuted;
    setState(() => _videoMuted = nextMuted);
    final session = _videoSession;
    if (session != null) {
      await widget.vaultStore.service.setVaultVideoMuted(
        nextMuted,
        textureId: session.textureId,
      );
    }
  }

  Future<void> _restoreSingleItem(VaultPhotoItem item) async {
    if (_busy) return;
    _stopVaultVoicePlayback();
    _disposeActiveVideo();
    setState(() => _busy = true);
    try {
      final result = await widget.vaultStore.restorePhotosFromVaultDetailed(
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
        vaultItemIds: <String>[item.id],
      );
      if (!mounted) return;
      if (result.isCompleted) {
        V3HapticsBridge.trigger('sparkle_charge');
        GlassToast.show(
          context,
          '已移出并还原至公开相册',
          theme: _darkroomTheme,
          icon: Icons.unarchive_outlined,
        );
      } else if (result.isInProgress) {
        V3HapticsBridge.trigger('glass_switch');
        GlassToast.show(
          context,
          '迁移尚在处理，将在重新解锁或重启后自动完成',
          theme: _darkroomTheme,
          icon: Icons.schedule_rounded,
        );
      } else {
        V3HapticsBridge.trigger('magnetic_snap');
        GlassToast.show(
          context,
          _describeVaultRestoreFailure(result),
          theme: _darkroomTheme,
          icon: Icons.error_outline_rounded,
        );
        return;
      }
      final remaining = widget.vaultStore.items;
      if (remaining.isEmpty) {
        _popViewerOnce();
      } else {
        final nextIndex = _currentIndex.clamp(0, remaining.length - 1);
        setState(() {
          _currentIndex = nextIndex;
          _isZoomed = false;
        });
        if (_pageController.hasClients) {
          _pageController.jumpToPage(nextIndex);
        }
      }
    } on VaultException catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        DiagnosticLogService.describeStructuredError(error.code),
        theme: _darkroomTheme,
        icon: Icons.error_outline_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '移出暗室失败，请稍后重试',
        theme: _darkroomTheme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteSingleItem(VaultPhotoItem item) async {
    if (_busy) return;
    final theme = _darkroomTheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        key: const Key('vault_viewer_delete_confirm_dialog'),
        backgroundColor: theme.surfaceSecondary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(theme.cardRadius),
          side: BorderSide(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        title: Text(
          '永久销毁这张照片？',
          style: ThemeTypography.sectionHeadingStyle(
            color: theme.textPrimary,
            fontSize: 17,
          ),
        ),
        content: SingleChildScrollView(
          child: Text(
            '销毁后将从暗室中彻底删除，不会进入回收站且无法找回。',
            style: ThemeTypography.bodyStyle(
              color: theme.textSecondary,
              fontSize: 13.8,
              height: 1.5,
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: Text(
              '取消',
              style: ThemeTypography.bodyStyle(
                color: theme.textSecondary,
                fontSize: 14,
              ),
            ),
          ),
          TextButton(
            key: const Key('vault_viewer_delete_confirm_btn'),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: Text(
              '永久销毁',
              style: ThemeTypography.bodyStyle(
                color: theme.dangerColor,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    _stopVaultVoicePlayback();
    _disposeActiveVideo();
    setState(() => _busy = true);
    try {
      await widget.vaultStore.deleteVaultItems(<String>[item.id]);
      if (!mounted) return;
      V3HapticsBridge.trigger('magnetic_snap');
      GlassToast.show(
        context,
        '已永久销毁该私密照片',
        theme: theme,
        icon: Icons.delete_forever_outlined,
      );
      final remaining = widget.vaultStore.items;
      if (remaining.isEmpty) {
        _popViewerOnce();
      } else {
        final nextIndex = _currentIndex.clamp(0, remaining.length - 1);
        setState(() {
          _currentIndex = nextIndex;
          _isZoomed = false;
        });
        if (_pageController.hasClients) {
          _pageController.jumpToPage(nextIndex);
        }
      }
    } on VaultException catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        DiagnosticLogService.describeStructuredError(error.code),
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '销毁照片失败，请稍后重试',
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showWhispersSheet(
    VaultPhotoItem item,
    AdaptivePhotoTheme theme,
  ) async {
    final allWhispers = <WhisperNote>[...item.presetWhispers, ...item.whispers];
    final VoiceNoteAttachment? voiceNote = widget.vaultStore.voiceNoteFor(
      item.id,
    );
    final String sheetTitle = allWhispers.isNotEmpty
        ? '私密悄悄话（${allWhispers.length}）'
        : '私密留声';
    bool autoClosedOnLock = false;
    await showGalleryModalSheet<void>(
      context: context,
      theme: theme,
      title: sheetTitle,
      trailing: Builder(
        builder: (modalCtx) => IconButton(
          tooltip: '关闭',
          onPressed: () {
            if (ModalRoute.of(modalCtx)?.isCurrent == true) {
              Navigator.of(modalCtx).pop();
            }
          },
          icon: Icon(
            Icons.close_rounded,
            size: 18,
            color: theme.textSecondary,
          ),
        ),
      ),
      maxHeightFactor: 0.68,
      contentPadding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
      builder: (sheetCtx) {
        return AnimatedBuilder(
          animation: widget.vaultStore,
          builder: (ctx, _) {
            if (!widget.vaultStore.isUnlocked) {
              if (!autoClosedOnLock) {
                autoClosedOnLock = true;
                _stopVaultVoicePlayback();
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (sheetCtx.mounted &&
                      ModalRoute.of(sheetCtx)?.isCurrent == true) {
                    Navigator.of(sheetCtx).pop();
                  }
                });
              }
              return SizedBox(
                key: const Key('vault_whispers_locked_shield'),
                height: 120,
                child: Center(
                  child: Icon(
                    Icons.lock_outline_rounded,
                    size: 28,
                    color: theme.textSecondary.withValues(alpha: 0.6),
                  ),
                ),
              );
            }
            final compact = MediaQuery.sizeOf(ctx).width <= 345;
            return SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  if (voiceNote != null) ...<Widget>[
                    VoiceNoteRecorderPlayerBar(
                      key: const Key('vault_whispers_voice_bar'),
                      theme: theme,
                      targetKey: _voiceTargetKeyFor(item.id),
                      note: voiceNote,
                      readOnly: true,
                      compact: compact,
                      isVault: true,
                      vaultId: item.id,
                    ),
                    if (allWhispers.isNotEmpty) const SizedBox(height: 10),
                  ],
                  for (final note in allWhispers)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        color: theme.cardSurfaceBg,
                        border: Border.all(
                          color: theme.cardBorderColor,
                          width: theme.cardBorderWidth,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  note.author,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.accent,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              if (note.timeLabel.isNotEmpty)
                                Text(
                                  note.timeLabel,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.textSecondary,
                                    fontSize: 11,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            note.text,
                            style: ThemeTypography.bodyStyle(
                              color: theme.textPrimary,
                              fontSize: 13.5,
                              height: 1.45,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildPhotoSlide(VaultPhotoItem item, AdaptivePhotoTheme theme) {
    final zoomCtrl = _zoomControllerFor(item.id);
    final provider = widget.vaultStore.imageProviderFor(
      item,
      maxDimension: 1600,
      allowAnimated: item.isAnimatedImage,
    );
    final activeSession =
        (_videoItemId == item.id && _videoSession != null)
            ? _videoSession
            : null;
    final double videoAspect = activeSession?.aspectRatio ??
        (item.width > 0 && item.height > 0
            ? item.width / item.height
            : 3 / 4);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _setPureMode(_showChrome),
      onDoubleTap: () => _toggleDoubleTapZoom(item.id),
      onLongPressStart: (_) {
        final note = widget.vaultStore.voiceNoteFor(item.id);
        if (note == null) return;
        final pb = VoiceNoteService.instance.playbackStateNotifier.value;
        final bool alreadyPlaying =
            pb.isPlaying &&
            pb.activeTargetKey == _voiceTargetKeyFor(item.id) &&
            pb.playingFileName == note.voiceFileName;
        if (alreadyPlaying) {
          _isLongPressPlayingVoice = false;
          return;
        }
        _isLongPressPlayingVoice = true;
        V3HapticsBridge.trigger('light_tap');
        unawaited(_toggleVaultVoice(item, forceStart: true));
      },
      onLongPressEnd: (_) {
        if (!_isLongPressPlayingVoice) return;
        _isLongPressPlayingVoice = false;
        _stopVaultVoicePlayback();
      },
      onLongPressCancel: () {
        if (!_isLongPressPlayingVoice) return;
        _isLongPressPlayingVoice = false;
        _stopVaultVoicePlayback();
      },
      child: InteractiveViewer(
        transformationController: zoomCtrl,
        minScale: 1.0,
        maxScale: 4.5,
        onInteractionUpdate: (_) {
          final zoomed = zoomCtrl.value.getMaxScaleOnAxis() > 1.04;
          if (zoomed != _isZoomed) {
            setState(() => _isZoomed = zoomed);
          }
        },
        onInteractionEnd: (_) {
          final zoomed = zoomCtrl.value.getMaxScaleOnAxis() > 1.04;
          if (zoomed != _isZoomed) {
            setState(() => _isZoomed = zoomed);
          }
        },
        child: Center(
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              Image(
                image: provider,
                fit: BoxFit.contain,
                gaplessPlayback: false,
                frameBuilder: (context, child, frame, wasSync) {
                  if (wasSync || frame != null) return child;
                  return SizedBox(
                    width: 28,
                    height: 28,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: theme.accent,
                    ),
                  );
                },
                errorBuilder: (context, _, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      Icons.broken_image_outlined,
                      size: 36,
                      color: theme.textSecondary,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '无法解密显示该照片',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              if (activeSession != null && _videoPlaying)
                Positioned.fill(
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: videoAspect.clamp(0.25, 4.0),
                      child: Texture(textureId: activeSession.textureId),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = _darkroomTheme;
    final store = widget.vaultStore;
    if (!store.isUnlocked || store.items.isEmpty) {
      return Scaffold(
        key: const Key('vault_viewer_locked_shield'),
        backgroundColor: theme.canvasBase,
        body: const SizedBox.expand(),
      );
    }

    final items = store.items;
    final safeIndex = _currentIndex.clamp(0, items.length - 1);
    final current = items[safeIndex];
    final isHearted = current.isHearted || current.extraHearts > 0;
    final heartCount = current.extraHearts > 0
        ? current.extraHearts
        : (current.isHearted ? 1 : 0);
    final whisperCount =
        current.whispers.length + current.presetWhispers.length;
    final VoiceNoteAttachment? voiceNote = store.voiceNoteFor(current.id);
    final bool hasWhispersOrVoice = whisperCount > 0 || voiceNote != null;
    final metaParts = <String>[
      if (current.takenDate.trim().isNotEmpty) current.takenDate.trim(),
      if (current.location.trim().isNotEmpty) current.location.trim(),
      if (current.originalAlbumTitle.trim().isNotEmpty)
        current.originalAlbumTitle.trim(),
    ];
    final isPlayingCurrent =
        _videoSession != null && _videoItemId == current.id && _videoPlaying;
    final viewerSpec = AppWindowSpec.of(context);
    final bool compactViewer = viewerSpec.isCompactHeight;
    final String trimmedCaption = current.caption.trim();
    final bool hasCompactTopInfo =
        trimmedCaption.isNotEmpty ||
        metaParts.isNotEmpty ||
        isHearted ||
        hasWhispersOrVoice;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarBrightness: Brightness.dark,
        statusBarIconBrightness: Brightness.light,
        systemNavigationBarColor: theme.canvasBase,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
      child: Scaffold(
        key: const Key('vault_photo_viewer_page'),
        backgroundColor: theme.canvasBase,
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            SurfaceTextureLayer(theme: theme),
            PageView.builder(
              controller: _pageController,
              physics: _isZoomed
                  ? const NeverScrollableScrollPhysics()
                  : const BouncingScrollPhysics(),
              itemCount: items.length,
              onPageChanged: (nextIndex) {
                final prevId = items[safeIndex].id;
                _resetZoomFor(prevId);
                _stopVaultVoicePlayback();
                _disposeActiveVideo();
                setState(() => _currentIndex = nextIndex);
                _syncCurrentVoicePlaying();
              },
              itemBuilder: (context, index) =>
                  _buildPhotoSlide(items[index], theme),
            ),
            if (_showChrome)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      7,
                      compactViewer ? 2 : 6,
                      12,
                      compactViewer ? 2 : 6,
                    ),
                    // 顶栏页码采用 Stack(Alignment.center) 独立居中，避免右侧 LIVE/静音钮将其左偏 60dp。
                    child: SizedBox(
                      height: 48,
                      child: Stack(
                        alignment: Alignment.center,
                        children: <Widget>[
                          Align(
                            alignment: Alignment.centerLeft,
                            child: GalleryBackButton(
                              key: const Key('vault_viewer_back_btn'),
                              theme: theme,
                              enabled: !_busy,
                              translucent: true,
                              tooltip: '关闭看图器',
                              onTap: _popViewerOnce,
                            ),
                          ),
                          IgnorePointer(
                            child: Container(
                              key: const Key('vault_viewer_page_indicator'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: theme.glassFillElevated,
                                border: Border.all(
                                  color: theme.cardBorderColor,
                                  width: theme.cardBorderWidth,
                                ),
                              ),
                              child: Text(
                                '${safeIndex + 1} / ${items.length}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.metaStyle(
                                  color: theme.textPrimary,
                                  fontSize: 12.2,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                          if (current.hasMotionVideo)
                            Align(
                              alignment: Alignment.centerRight,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Semantics(
                                    button: true,
                                    label: isPlayingCurrent ? '暂停实况' : '播放实况',
                                    child: SpringPressable(
                                      key: const Key('vault_viewer_live_btn'),
                                      onTap: _videoLoading
                                          ? null
                                          : () => unawaited(
                                              _toggleLiveVideo(current),
                                            ),
                                      borderRadius: 999,
                                      rippleColor: theme.accent,
                                      child: Container(
                                        constraints: const BoxConstraints(
                                          minHeight: 36,
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 6,
                                        ),
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          color: isPlayingCurrent
                                              ? theme.accentSoft
                                              : theme.glassFillElevated,
                                          border: Border.all(
                                            color: isPlayingCurrent
                                                ? theme.accent
                                                : theme.cardBorderColor,
                                            width: theme.cardBorderWidth,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            if (_videoLoading)
                                              SizedBox(
                                                width: 13,
                                                height: 13,
                                                child:
                                                    CircularProgressIndicator(
                                                      strokeWidth: 1.8,
                                                      color: theme.accent,
                                                    ),
                                              )
                                            else
                                              Icon(
                                                isPlayingCurrent
                                                    ? Icons.pause_rounded
                                                    : Icons
                                                          .motion_photos_on_rounded,
                                                size: 15,
                                                color: isPlayingCurrent
                                                    ? theme.accent
                                                    : theme.textPrimary,
                                              ),
                                            const SizedBox(width: 4),
                                            Text(
                                              'LIVE',
                                              style: ThemeTypography.metaStyle(
                                                color: isPlayingCurrent
                                                    ? theme.accent
                                                    : theme.textPrimary,
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Semantics(
                                    button: true,
                                    label: _videoMuted ? '取消静音' : '静音',
                                    child: SpringPressable(
                                      key: const Key('vault_viewer_mute_btn'),
                                      onTap: () => unawaited(_toggleVideoMute()),
                                      borderRadius: 999,
                                      rippleColor: theme.accent,
                                      child: Container(
                                        width: 36,
                                        height: 36,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: theme.glassFillElevated,
                                          border: Border.all(
                                            color: theme.cardBorderColor,
                                            width: theme.cardBorderWidth,
                                          ),
                                        ),
                                        child: Icon(
                                          _videoMuted
                                              ? Icons.volume_off_rounded
                                              : Icons.volume_up_rounded,
                                          size: 16,
                                          color: theme.textPrimary,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            if (_showChrome)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      12,
                      0,
                      12,
                      compactViewer ? 6 : 12,
                    ),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: 560.0,
                          maxHeight:
                              viewerSpec.height *
                              (compactViewer ? 0.42 : 0.38),
                        ),
                        child: Container(
                          padding: compactViewer
                              ? const EdgeInsets.fromLTRB(12, 8, 12, 8)
                              : const EdgeInsets.fromLTRB(14, 12, 14, 12),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(
                              compactViewer
                                  ? math.min(16.0, theme.cardRadius)
                                  : theme.cardRadius,
                            ),
                            color: theme.glassFillElevated,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: SingleChildScrollView(
                            physics: const BouncingScrollPhysics(),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                if (compactViewer) ...<Widget>[
                                  if (hasCompactTopInfo) ...<Widget>[
                                    Row(
                                      children: <Widget>[
                                        if (trimmedCaption.isNotEmpty ||
                                            metaParts.isNotEmpty)
                                          Expanded(
                                            child: Text(
                                              trimmedCaption.isNotEmpty
                                                  ? (metaParts.isNotEmpty
                                                        ? '$trimmedCaption · ${metaParts.join(' · ')}'
                                                        : trimmedCaption)
                                                  : metaParts.join(' · '),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: ThemeTypography.metaStyle(
                                                color: trimmedCaption.isNotEmpty
                                                    ? theme.textPrimary
                                                    : theme.textSecondary,
                                                fontSize: 12.2,
                                                fontWeight:
                                                    trimmedCaption.isNotEmpty
                                                        ? FontWeight.w500
                                                        : FontWeight.w400,
                                              ),
                                            ),
                                          )
                                        else
                                          const Spacer(),
                                        if (isHearted) ...<Widget>[
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                              color: theme.accentSoft,
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: <Widget>[
                                                Icon(
                                                  Icons.favorite_rounded,
                                                  size: 11,
                                                  color: theme.accent,
                                                ),
                                                const SizedBox(width: 3),
                                                Text(
                                                  '$heartCount',
                                                  style:
                                                      ThemeTypography.metaStyle(
                                                        color: theme.accent,
                                                        fontSize: 10.5,
                                                        fontWeight:
                                                            FontWeight.w500,
                                                      ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                        if (hasWhispersOrVoice) ...<Widget>[
                                          const SizedBox(width: 6),
                                          Flexible(
                                            flex: 0,
                                            child: ConstrainedBox(
                                              constraints: const BoxConstraints(
                                                maxWidth: 148,
                                              ),
                                              child: SpringPressable(
                                                key: const Key(
                                                  'vault_viewer_whispers_btn',
                                                ),
                                                onTap: () => unawaited(
                                                  _showWhispersSheet(
                                                    current,
                                                    theme,
                                                  ),
                                                ),
                                                borderRadius: 999,
                                                rippleColor: theme.accent,
                                                child: Container(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 8,
                                                        vertical: 2.5,
                                                      ),
                                                  decoration: BoxDecoration(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          999,
                                                        ),
                                                    color: theme.cardSurfaceBg,
                                                    border: Border.all(
                                                      color:
                                                          theme.cardBorderColor,
                                                      width:
                                                          theme.cardBorderWidth,
                                                    ),
                                                  ),
                                                  child: Text(
                                                    whisperCount > 0 &&
                                                            voiceNote != null
                                                        ? '悄悄话 $whisperCount · 留声'
                                                        : (whisperCount > 0
                                                              ? '悄悄话 $whisperCount'
                                                              : '私密留声'),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style:
                                                        ThemeTypography.metaStyle(
                                                          color:
                                                              theme.textPrimary,
                                                          fontSize: 10.8,
                                                        ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 6),
                                  ],
                                ] else ...<Widget>[
                                if (trimmedCaption.isNotEmpty) ...<Widget>[
                                  Text(
                                    trimmedCaption,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.sectionHeadingStyle(
                                      color: theme.textPrimary,
                                      fontSize: 14.5,
                                      height: 1.4,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                ],
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: <Widget>[
                                    if (metaParts.isNotEmpty)
                                      Text(
                                        metaParts.join(' · '),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: ThemeTypography.metaStyle(
                                          color: theme.textSecondary,
                                          fontSize: 11.8,
                                        ),
                                      ),
                                    if (isHearted)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            999,
                                          ),
                                          color: theme.accentSoft,
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            Icon(
                                              Icons.favorite_rounded,
                                              size: 11,
                                              color: theme.accent,
                                            ),
                                            const SizedBox(width: 3),
                                            Text(
                                              '$heartCount',
                                              style: ThemeTypography.metaStyle(
                                                color: theme.accent,
                                                fontSize: 11,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    if (hasWhispersOrVoice)
                                      SpringPressable(
                                        key: const Key(
                                          'vault_viewer_whispers_btn',
                                        ),
                                        onTap: () => unawaited(
                                          _showWhispersSheet(current, theme),
                                        ),
                                        borderRadius: 999,
                                        rippleColor: theme.accent,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(
                                              999,
                                            ),
                                            color: theme.cardSurfaceBg,
                                            border: Border.all(
                                              color: theme.cardBorderColor,
                                              width: theme.cardBorderWidth,
                                            ),
                                          ),
                                          child: Text(
                                            whisperCount > 0 &&
                                                    voiceNote != null
                                                ? '悄悄话 $whisperCount · 留声'
                                                : (whisperCount > 0
                                                      ? '悄悄话 $whisperCount'
                                                      : '私密留声'),
                                            style: ThemeTypography.metaStyle(
                                              color: theme.textPrimary,
                                              fontSize: 11,
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                              if (voiceNote != null) ...<Widget>[
                                SizedBox(height: compactViewer ? 4 : 8),
                                VoiceNoteRecorderPlayerBar(
                                  key: const Key('vault_viewer_voice_bar'),
                                  theme: theme,
                                  targetKey: _voiceTargetKeyFor(current.id),
                                  note: voiceNote,
                                  readOnly: true,
                                  compact: true,
                                  isVault: true,
                                  vaultId: current.id,
                                ),
                              ],
                              if (!compactViewer ||
                                  voiceNote != null)
                                SizedBox(height: compactViewer ? 6 : 10),
                              Row(
                                children: <Widget>[
                                  Expanded(
                                    child: Semantics(
                                      button: true,
                                      label: '移出暗室',
                                      child: SpringPressable(
                                        key: const Key(
                                          'vault_viewer_restore_btn',
                                        ),
                                        onTap: _busy
                                            ? null
                                            : () => unawaited(
                                                _restoreSingleItem(current),
                                              ),
                                        borderRadius: 12,
                                        rippleColor: theme.accent,
                                        child: Container(
                                          constraints: BoxConstraints(
                                            minHeight: compactViewer ? 34 : 42,
                                          ),
                                          padding: EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: compactViewer ? 5 : 8,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(
                                              12,
                                            ),
                                            color: theme.controlActiveBg,
                                          ),
                                          child: Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: <Widget>[
                                              Icon(
                                                Icons.unarchive_outlined,
                                                size: 15,
                                                color: theme.controlActiveFg,
                                              ),
                                              const SizedBox(width: 5),
                                              Flexible(
                                                child: Text(
                                                  '移出暗室',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style:
                                                      ThemeTypography.bodyStyle(
                                                        color: theme
                                                            .controlActiveFg,
                                                        fontSize: compactViewer
                                                            ? 12.2
                                                            : 13,
                                                        fontWeight:
                                                            FontWeight.w500,
                                                        height: 1.2,
                                                      ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Semantics(
                                      button: true,
                                      label: '永久销毁',
                                      child: SpringPressable(
                                        key: const Key(
                                          'vault_viewer_delete_btn',
                                        ),
                                        onTap: _busy
                                            ? null
                                            : () => unawaited(
                                                _deleteSingleItem(current),
                                              ),
                                        borderRadius: 12,
                                        rippleColor: theme.dangerColor,
                                        child: Container(
                                          constraints: BoxConstraints(
                                            minHeight: compactViewer ? 34 : 42,
                                          ),
                                          padding: EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: compactViewer ? 5 : 8,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(
                                              12,
                                            ),
                                            color: theme.dangerColor.withValues(
                                              alpha: 0.2,
                                            ),
                                            border: Border.all(
                                              color: theme.dangerColor
                                                  .withValues(alpha: 0.45),
                                              width: theme.cardBorderWidth,
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: <Widget>[
                                              Icon(
                                                Icons.delete_forever_outlined,
                                                size: 15,
                                                color: theme.dangerColor,
                                              ),
                                              const SizedBox(width: 5),
                                              Flexible(
                                                child: Text(
                                                  '永久销毁',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style:
                                                      ThemeTypography.bodyStyle(
                                                        color:
                                                            theme.dangerColor,
                                                        fontSize: compactViewer
                                                            ? 12.2
                                                            : 13,
                                                        fontWeight:
                                                            FontWeight.w500,
                                                        height: 1.2,
                                                      ),
                                                ),
                                              ),
                                            ],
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
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (!_showChrome) ...<Widget>[
              if (current.hasMotionVideo)
                Positioned(
                  left: 14,
                  bottom:
                      math.max(MediaQuery.paddingOf(context).bottom, 20.0) +
                      10.0,
                  child: RepaintBoundary(
                    child: ViewerPureCornerBeacon(
                      key: const Key('vault_pure_motion_dot'),
                      semanticLabel: isPlayingCurrent ? '暂停实况画面' : '播放实况画面',
                      dotColor: theme.accent,
                      isActive: isPlayingCurrent,
                      showMiniBarsWhenActive: false,
                      onTap: () {
                        if (!_videoLoading) {
                          unawaited(_toggleLiveVideo(current));
                        }
                      },
                    ),
                  ),
                ),
              if (voiceNote != null)
                Positioned(
                  right: 14,
                  bottom:
                      math.max(MediaQuery.paddingOf(context).bottom, 20.0) +
                      10.0,
                  child: RepaintBoundary(
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _isCurrentVoicePlayingNotifier,
                      builder: (context, isVoicePlaying, _) {
                        return ViewerPureCornerBeacon(
                          key: const Key('vault_pure_voice_dot'),
                          semanticLabel: isVoicePlaying ? '暂停私密留声' : '播放私密留声',
                          dotColor: theme.accent,
                          isActive: isVoicePlaying,
                          showMiniBarsWhenActive: true,
                          onTap: () {
                            V3HapticsBridge.trigger('light_tap');
                            unawaited(_toggleVaultVoice(current));
                          },
                        );
                      },
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

String _describeVaultRestoreFailure(VaultTransferResult result) {
  final code = result.errorCode?.trim();
  if (code != null && code.isNotEmpty) {
    return DiagnosticLogService.describeStructuredError(code);
  }
  final msg = result.message.trim();
  if (msg.isNotEmpty) {
    return msg;
  }
  return '移出暗室失败，请稍后重试';
}
