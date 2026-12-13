import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../services/haptics_service.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/couple_sync_protocol.dart';
import '../services/sync/sync_transfer_queue_models.dart';
import '../services/vault_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';
import '../widgets/sync_transfer_queue_sheet.dart';
import 'couple_activity_feed_page.dart';
import 'couple_match_triage_page.dart';
import 'couple_space_hub_page.dart';
import 'couple_sync_center_page.dart';

/// V11.2 全站统一温柔排他绑定拦截弹窗（R1 根治死砖死锁版）：
/// - 当本地处于真实已配对态时，清晰说明唯一排他原则并提供「前往管理当前绑定」或「解除当前绑定」可达出口；
/// - 当本地显示为未配对（1/2 成员单人离线）却触发硬件排他锁冲突时，识别为异常残留孤儿锁，
///   直接提供「清除异常残留锁」主按钮，一键清理并恢复配对，绝不给死胡同弹窗把设备锁成砖头！
Future<void> showExclusiveBindingBlockedDialog(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required CoupleSpaceStore store,
  PairingExclusiveLockException? exception,
  VoidCallback? onManageCurrentBinding,
  VoidCallback? onOpenGracefulUnbind,
  Future<void> Function()? onCancelPendingPairing,
  Future<void> Function()? onResetOrphanLock,
}) async {
  final bool isOrphanHardwareLock = store.isOrphanHardwareLockConflict(
    exception,
  );
  final code = exception?.code ??
      (store.isPaired
          ? PairingExclusiveLockCode.alreadyPaired
          : PairingExclusiveLockCode.pairingPendingLocked);
  final space = store.space;
  final String rawExceptionPartner =
      exception?.currentPartnerName.trim() ?? '';
  final partnerName = rawExceptionPartner.isNotEmpty
      ? rawExceptionPartner
      : (space.partner?.displayName.trim().isNotEmpty == true
            ? space.partner!.displayName.trim()
            : 'Ta');
  final spaceName = space.spaceName.trim().isNotEmpty
      ? space.spaceName.trim()
      : '我们的记忆空间';

  final bool hasExplicitNonPairedException =
      exception != null &&
      exception.code != PairingExclusiveLockCode.alreadyPaired;
  final bool isAlreadyPaired =
      !isOrphanHardwareLock &&
      (code == PairingExclusiveLockCode.alreadyPaired ||
          (!hasExplicitNonPairedException && store.isPaired));
  final bool isPendingLocked =
      !isOrphanHardwareLock &&
      !isAlreadyPaired &&
      (code == PairingExclusiveLockCode.pairingPendingLocked ||
          (!hasExplicitNonPairedException &&
              store.pairingState == CouplePairingState.pairingPending));
  final bool isDeviceLimitReached =
      code == PairingExclusiveLockCode.deviceLimitReached;

  final String title = isOrphanHardwareLock
      ? '检测到异常残留的绑定锁'
      : (isAlreadyPaired
            ? '当前已处于双人绑定中'
            : (isPendingLocked
                  ? '当前有进行中的火漆邀请'
                  : switch (code) {
                      PairingExclusiveLockCode.inviteAlreadyConsumed =>
                        '该火漆信物已使用',
                      PairingExclusiveLockCode.inviteExpired => '该火漆信物已过期',
                      PairingExclusiveLockCode.challengeMismatch => '核验口令不匹配',
                      PairingExclusiveLockCode.spaceUnboundTombstone =>
                        '该空间已解绑停用',
                      PairingExclusiveLockCode.deviceAuthAlreadyUsed =>
                        '该设备授权码已使用',
                      PairingExclusiveLockCode.deviceLimitReached =>
                        '本账号已绑定满 ${CoupleMember.maxDevicesPerMember} 台设备',
                      _ => '无法完成本次配对操作',
                    }));

  final String message = isOrphanHardwareLock
      ? '本机当前处于单人未配对状态，但系统安全存储中残留了上次未清理完的排他绑定锁。点击下方「清除异常残留锁」即可立即恢复配对，不会删除本机任何照片。'
      : (isAlreadyPaired
            ? '你当前已与「$partnerName」绑定在《$spaceName》双人空间。为守护双人空间的唯一与私密，在解除当前绑定前，无法再与其他人建立配对或加入其他空间。'
            : (isPendingLocked
                  ? '你发起的《$spaceName》火漆邀请仍在有效期内。若想扫描加入他人的双人空间，请先取消当前待配对邀请。'
                  : (isDeviceLimitReached
                        ? '本账号最多可绑定 ${CoupleMember.maxDevicesPerMember} 台设备。请先在下方「成员与设备」列表中移除一台不再使用的闲置设备，再重新添加新设备。'
                        : (exception?.message ??
                              '当前信物校验未通过，为守护双人空间私密性已自动拦截。'))));

  final IconData iconData = isOrphanHardwareLock
      ? Icons.lock_reset_rounded
      : (isAlreadyPaired
            ? Icons.favorite_rounded
            : (isPendingLocked
                  ? Icons.hourglass_top_rounded
                  : (isDeviceLimitReached
                        ? Icons.devices_other_rounded
                        : Icons.shield_outlined)));

  unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
  await showDialog<void>(
    context: context,
    builder: (dCtx) {
      var resettingOrphan = false;
      return StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          return AlertDialog(
            key: const Key('exclusive_binding_blocked_dialog'),
            backgroundColor: theme.paperFrameBg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(22),
              side: BorderSide(
                color: theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
            ),
            title: Row(
              children: <Widget>[
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isOrphanHardwareLock
                        ? theme.dangerColor.withValues(alpha: 0.14)
                        : theme.accentSoft,
                  ),
                  child: Icon(
                    iconData,
                    size: 18,
                    color: isOrphanHardwareLock
                        ? theme.dangerColor
                        : theme.accent,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: 16.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Text(
                message,
                style: ThemeTypography.bodyStyle(
                  color: theme.textSecondary,
                  fontSize: 13.6,
                  height: 1.55,
                ),
              ),
            ),
            actions: <Widget>[
              if (isOrphanHardwareLock)
                TextButton(
                  key: const Key('exclusive_lock_reset_orphan_btn'),
                  onPressed: resettingOrphan
                      ? null
                      : () async {
                          setDialogState(() => resettingOrphan = true);
                          var resetSucceeded = true;
                          try {
                            if (onResetOrphanLock != null) {
                              await onResetOrphanLock();
                              resetSucceeded = !store.hasOrphanNativeBindingLock;
                            } else {
                              resetSucceeded =
                                  await store.forceResetOrphanBindingLock();
                            }
                          } catch (_) {
                            resetSucceeded = false;
                          } finally {
                            if (dialogCtx.mounted &&
                                ModalRoute.of(dialogCtx)?.isCurrent == true) {
                              Navigator.of(dialogCtx).pop();
                            }
                          }
                          if (onResetOrphanLock == null && context.mounted) {
                            GlassToast.show(
                              context,
                              resetSucceeded
                                  ? '已清除异常残留的绑定锁，现在可以重新配对'
                                  : '未能清除硬件残留锁，请重启应用后重试',
                              theme: theme,
                              icon: resetSucceeded
                                  ? Icons.lock_open_rounded
                                  : Icons.error_outline_rounded,
                            );
                          }
                        },
                  child: Text(
                    resettingOrphan ? '正在清除…' : '清除异常残留锁',
                    style: ThemeTypography.bodyStyle(
                      color: theme.dangerColor,
                      fontSize: 13.6,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              if (isAlreadyPaired && onManageCurrentBinding != null)
                TextButton(
                  key: const Key('exclusive_lock_manage_btn'),
                  onPressed: () {
                    if (ModalRoute.of(dialogCtx)?.isCurrent == true) {
                      Navigator.of(dialogCtx).pop();
                    }
                    onManageCurrentBinding();
                  },
                  child: Text(
                    '前往管理当前绑定',
                    style: ThemeTypography.bodyStyle(
                      color: theme.accent,
                      fontSize: 13.4,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              if (isAlreadyPaired &&
                  onManageCurrentBinding == null &&
                  onOpenGracefulUnbind != null)
                TextButton(
                  key: const Key('exclusive_lock_unbind_btn'),
                  onPressed: () {
                    if (ModalRoute.of(dialogCtx)?.isCurrent == true) {
                      Navigator.of(dialogCtx).pop();
                    }
                    onOpenGracefulUnbind();
                  },
                  child: Text(
                    '解除当前绑定',
                    style: ThemeTypography.bodyStyle(
                      color: theme.dangerColor,
                      fontSize: 13.4,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              if (isPendingLocked)
                TextButton(
                  key: const Key('exclusive_lock_cancel_pending_btn'),
                  onPressed: () async {
                    if (ModalRoute.of(dialogCtx)?.isCurrent == true) {
                      Navigator.of(dialogCtx).pop();
                    }
                    if (onCancelPendingPairing != null) {
                      await onCancelPendingPairing();
                    } else {
                      await store.cancelPendingPairing();
                    }
                  },
                  child: Text(
                    '取消当前待配对',
                    style: ThemeTypography.bodyStyle(
                      color: theme.dangerColor,
                      fontSize: 13.4,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              TextButton(
                key: const Key('exclusive_lock_ack_btn'),
                onPressed: resettingOrphan
                    ? null
                    : () {
                        if (ModalRoute.of(dialogCtx)?.isCurrent == true) {
                          Navigator.of(dialogCtx).pop();
                        }
                      },
                child: Text(
                  isPendingLocked ? '继续等待' : '知道了',
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 13.6,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          );
        },
      );
    },
  );
}

/// V11.1 大一统「双人同框共管中心」四大工作区页签。
enum CoupleCoManageTab {
  space('space', '空间与设备', '空间管理', '空间'),
  sync('sync', '同步与备份', '同步备份', '同步'),
  activity('activity', '动态与回收站', '同框动态', '动态'),
  triage('triage', '双人默契挑图', '默契挑图', '挑图');

  const CoupleCoManageTab(
    this.keyName,
    this.title,
    this.compactTabletLabel,
    this.shortLabel,
  );

  final String keyName;
  final String title;
  final String compactTabletLabel;
  final String shortLabel;
}

/// V11.1 大一统双人同框管理中心：
/// - **未配对态**：极简聚焦火漆配对与扫码加入，不堆砌空的回收站与无效同步表单，
///   点击顶部状态胶囊可随时审阅「单人 0 字节外联公示」；
/// - **已配对态**：
///   - 平板横屏（[AppWindowSpec.useLeftNavRail]）：左侧柔和圆角悬浮二级导航卡 + 右侧即切主工作区；
///   - 平板竖屏：居中限宽分段导航 + [AppWindowSpec.contentMaxWidth] 版心约束；
///   - 手机端：顶部轻分段切换，4 个子模块同页无缝切换，告别多层路由迷路。
class CoupleCoManageCenterPage extends StatefulWidget {
  const CoupleCoManageCenterPage({
    super.key,
    required this.store,
    required this.theme,
    this.initialTab = CoupleCoManageTab.space,
    this.photoThumbnailBuilder,
    this.photoPreviewBuilder,
    this.onOpenPhoto,
    this.onConnectLan,
    this.onConnectLanWithCandidates,
    this.onConnectWebDav,
    this.onConnectCloud,
    this.webDavTransportFactory,
    this.cloudTransportFactory,
    this.albumId = 'album_default',
    this.albumTitle = '双人默契挑图',
    this.candidatePhotoIds,
    this.coupleLibraryBridge,
    this.onCreateMatchedAlbum,
    this.onStarMatchedPhotos,
    this.nowMsProvider,
    this.themeListenable,
    this.themeResolver,
    this.vaultStore,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final CoupleCoManageTab initialTab;
  final Widget Function(BuildContext context, String photoId)?
  photoThumbnailBuilder;
  final Widget Function(BuildContext context, String photoId)?
  photoPreviewBuilder;
  final ValueChanged<String>? onOpenPhoto;
  final Future<bool> Function(String host, int port)? onConnectLan;
  final Future<bool> Function(
    String host,
    int port,
    List<String> candidateHosts,
  )?
  onConnectLanWithCandidates;
  final Future<bool> Function(SyncTransportConfig config)? onConnectWebDav;
  final Future<bool> Function(SyncTransportConfig config)? onConnectCloud;
  final CoupleSyncTransport Function()? webDavTransportFactory;
  final CoupleSyncTransport Function()? cloudTransportFactory;
  final String albumId;
  final String albumTitle;
  final List<String>? candidatePhotoIds;
  final CoupleLibraryBridge? coupleLibraryBridge;
  final Future<Object?> Function(List<String> photoIds)? onCreateMatchedAlbum;
  final Future<Object?> Function(List<String> photoIds)? onStarMatchedPhotos;
  final int Function()? nowMsProvider;
  final Listenable? themeListenable;
  final AdaptivePhotoTheme Function()? themeResolver;
  final VaultStore? vaultStore;

  @override
  State<CoupleCoManageCenterPage> createState() =>
      _CoupleCoManageCenterPageState();
}

class _CoupleCoManageCenterPageState extends State<CoupleCoManageCenterPage> {
  final GlobalKey _spacePaneKey = GlobalKey(debugLabel: 'co_manage_pane_space');
  final GlobalKey _syncPaneKey = GlobalKey(debugLabel: 'co_manage_pane_sync');
  final GlobalKey _activityPaneKey = GlobalKey(
    debugLabel: 'co_manage_pane_activity',
  );
  final GlobalKey _triagePaneKey = GlobalKey(
    debugLabel: 'co_manage_pane_triage',
  );
  final Set<CoupleCoManageTab> _visitedTabs = <CoupleCoManageTab>{};
  late CoupleCoManageTab _activeTab;
  bool _allowSoloSyncPreview = false;
  bool _zeroNetworkSheetOpen = false;
  late bool _wasPaired;
  late Listenable _mergedListenable;

  AdaptivePhotoTheme get _activeTheme =>
      widget.themeResolver?.call() ?? widget.theme;

  void _rebuildMergedListenable() {
    _mergedListenable = widget.themeListenable == null
        ? widget.store
        : Listenable.merge(<Listenable>[widget.store, widget.themeListenable!]);
  }

  @override
  void initState() {
    super.initState();
    _activeTab = widget.initialTab;
    _visitedTabs.add(_activeTab);
    _wasPaired = widget.store.isPaired;
    if (!_wasPaired && widget.initialTab == CoupleCoManageTab.sync) {
      _allowSoloSyncPreview = true;
    }
    _rebuildMergedListenable();
    widget.store.addListener(_onStoreChanged);
  }

  @override
  void didUpdateWidget(covariant CoupleCoManageCenterPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool storeChanged = !identical(oldWidget.store, widget.store);
    final bool themeListenableChanged = !identical(
      oldWidget.themeListenable,
      widget.themeListenable,
    );
    if (storeChanged) {
      oldWidget.store.removeListener(_onStoreChanged);
      widget.store.addListener(_onStoreChanged);
      _wasPaired = widget.store.isPaired;
      _allowSoloSyncPreview =
          !_wasPaired && widget.initialTab == CoupleCoManageTab.sync;
      _activeTab = _wasPaired
          ? widget.initialTab
          : (_allowSoloSyncPreview
                ? CoupleCoManageTab.sync
                : CoupleCoManageTab.space);
      _visitedTabs
        ..clear()
        ..add(_activeTab);
    } else if (oldWidget.initialTab != widget.initialTab) {
      _activeTab = widget.initialTab;
      _visitedTabs.add(_activeTab);
      if (!widget.store.isPaired) {
        _allowSoloSyncPreview = widget.initialTab == CoupleCoManageTab.sync;
      }
    }
    if (storeChanged || themeListenableChanged) {
      _rebuildMergedListenable();
    }
  }

  void _onStoreChanged() {
    if (!mounted) return;
    final bool nowPaired = widget.store.isPaired;
    if (_wasPaired && !nowPaired) {
      // 解绑后立即退出单人同步预览并回到火漆配对空间页
      _wasPaired = false;
      setState(() {
        _allowSoloSyncPreview = false;
        _activeTab = CoupleCoManageTab.space;
        _visitedTabs
          ..clear()
          ..add(CoupleCoManageTab.space);
      });
    } else if (!_wasPaired && nowPaired) {
      _wasPaired = true;
      if (_allowSoloSyncPreview) {
        setState(() {
          _allowSoloSyncPreview = false;
        });
      }
    }
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _selectTab(CoupleCoManageTab tab) {
    if (_activeTab == tab) return;
    unawaited(HapticsService.instance.trigger(HapticCue.glassSwitch));
    setState(() {
      _activeTab = tab;
      _visitedTabs.add(tab);
      if (tab == CoupleCoManageTab.space) {
        _allowSoloSyncPreview = false;
      }
    });
  }

  int _computeActiveSharedTrashCount() {
    final int nowMs =
        widget.nowMsProvider?.call() ?? DateTime.now().millisecondsSinceEpoch;
    final String myId = widget.store.myMemberId;
    int count = 0;
    for (final entry in widget.store.mergeEngine.trashBin.values) {
      if (entry.isRestored || entry.isExpiredAt(nowMs)) continue;
      final String canonical = widget.store.mergeEngine.resolveCanonicalPhotoId(
        entry.photoId,
      );
      final photo = widget.store.mergeEngine.photos[canonical];
      if (photo != null && photo.hiddenByMemberIds.contains(myId)) continue;
      count += 1;
    }
    return count;
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  Future<void> _openSoloZeroNetworkSheet() async {
    if (_zeroNetworkSheetOpen) return;
    _zeroNetworkSheetOpen = true;
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    try {
      await showGalleryModalSheet<void>(
        context: context,
        theme: _activeTheme,
        themeListenable: widget.themeListenable,
        themeResolver: widget.themeResolver,
        title: '仅保存在本机',
        subtitle: '未配对伴侣前，照片与回忆全部留在当前设备，不会主动联网',
        sheetKey: const Key('solo_zero_network_audit_sheet'),
        builder: (sheetCtx) {
          return AnimatedBuilder(
            animation: widget.store,
            builder: (ctx, _) {
              final AdaptivePhotoTheme sheetTheme =
                  GalleryModalSheetScope.themeOf(ctx) ?? _activeTheme;
              final audit = widget.store.trafficAudit;
              return SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    OpticalSurfaceCard(
                      key: const Key('solo_zero_network_banner'),
                      theme: sheetTheme,
                      padding: const EdgeInsets.all(16),
                      showRim: false,
                      suppressShadow: true,
                      child: Wrap(
                        spacing: 12,
                        runSpacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        alignment: WrapAlignment.spaceBetween,
                        children: <Widget>[
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Container(
                                width: 42,
                                height: 42,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: sheetTheme.successColor.withValues(
                                    alpha: 0.14,
                                  ),
                                ),
                                child: Icon(
                                  Icons.verified_user_outlined,
                                  size: 20,
                                  color: sheetTheme.successColor,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Flexible(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      '当前联网同步流量',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          ThemeTypography.editorialCaptionStyle(
                                            color: sheetTheme.textSecondary,
                                            fontSize: 12,
                                          ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      _formatBytes(audit.totalBytes),
                                      key: const Key('solo_zero_bytes_badge'),
                                      style:
                                          ThemeTypography.displayNumeralStyle(
                                            color: sheetTheme.successColor,
                                            fontSize: 24,
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: sheetTheme.successColor.withValues(
                                alpha: 0.12,
                              ),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '隐私暗室永不上传',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.monoMetaStyle(
                                color: sheetTheme.successColor,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    OpticalSurfaceCard(
                      theme: sheetTheme,
                      color: sheetTheme.surfaceSecondary.withValues(
                        alpha: 0.45,
                      ),
                      padding: const EdgeInsets.all(14),
                      showRim: false,
                      suppressShadow: true,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          _ZeroNetworkBullet(
                            theme: sheetTheme,
                            icon: Icons.wifi_off_rounded,
                            text:
                                '未配对状态下不会主动联网，照片、留言与回忆全部只保存在本机。',
                          ),
                          const SizedBox(height: 10),
                          _ZeroNetworkBullet(
                            theme: sheetTheme,
                            icon: Icons.lock_outline_rounded,
                            text:
                                '配对完成后，两台设备连上同一 Wi-Fi 或个人热点即会自动同步；隐私暗室永远只留在本机。',
                          ),
                          const SizedBox(height: 10),
                          _ZeroNetworkBullet(
                            theme: sheetTheme,
                            icon: Icons.receipt_long_outlined,
                            text:
                                '当前同步记录：${audit.recentEntries.length} 条（上传 ${_formatBytes(audit.totalBytesSent)} · 下载 ${_formatBytes(audit.totalBytesReceived)}）。',
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    LayoutBuilder(
                      builder: (btnCtx, btnConstraints) {
                        final double textScale = MediaQuery.textScalerOf(
                          btnCtx,
                        ).scale(1.0);
                        final bool stackButtons =
                            btnConstraints.maxWidth < 310 ||
                            (btnConstraints.maxWidth < 360 &&
                                textScale >= 1.35);
                        final Widget previewBtn = Semantics(
                          button: true,
                          label: '查看同步设置',
                          child: SpringPressable(
                            key: const Key('solo_preview_sync_audit_btn'),
                            onTap: () {
                              if (ModalRoute.of(sheetCtx)?.isCurrent == true) {
                                Navigator.of(sheetCtx).pop();
                              }
                              if (!mounted) return;
                              setState(() {
                                _allowSoloSyncPreview = true;
                                _activeTab = CoupleCoManageTab.sync;
                                _visitedTabs.add(CoupleCoManageTab.sync);
                              });
                            },
                            borderRadius: 14,
                            child: Container(
                              constraints: const BoxConstraints(minHeight: 44),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: sheetTheme.surfaceSecondary.withValues(
                                  alpha: 0.65,
                                ),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: sheetTheme.cardBorderColor,
                                  width: 0.6,
                                ),
                              ),
                              child: Text(
                                '查看同步设置',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.bodyStyle(
                                  color: sheetTheme.textPrimary,
                                  fontSize: 13.4,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                        );
                        final Widget ackBtn = Semantics(
                          button: true,
                          label: '关闭本机隐私说明',
                          child: SpringPressable(
                            onTap: () {
                              if (ModalRoute.of(sheetCtx)?.isCurrent == true) {
                                Navigator.of(sheetCtx).pop();
                              }
                            },
                            borderRadius: 14,
                            child: Container(
                              constraints: const BoxConstraints(minHeight: 44),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: sheetTheme.controlActiveBg,
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Text(
                                '知道了',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.bodyStyle(
                                  color: sheetTheme.controlActiveFg,
                                  fontSize: 13.6,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        );
                        if (stackButtons) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              previewBtn,
                              const SizedBox(height: 10),
                              ackBtn,
                            ],
                          );
                        }
                        return Row(
                          children: <Widget>[
                            Expanded(child: previewBtn),
                            const SizedBox(width: 10),
                            Expanded(child: ackBtn),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              );
            },
          );
        },
      );
    } finally {
      _zeroNetworkSheetOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppWindowSpec.of(context);

    return AnimatedBuilder(
      animation: _mergedListenable,
      builder: (context, _) {
        final AdaptivePhotoTheme activeTheme = _activeTheme;
        final space = widget.store.space;
        final bool isPaired = space.isPaired;
        final int pendingCount = widget.store.pendingOfflineOpCount;
        final int unreadCount = widget.store.unreadActivityCount;
        final int sharedTrashCount = _computeActiveSharedTrashCount();

        final SystemUiOverlayStyle overlayStyle = SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: activeTheme.statusBarIconBrightness,
          statusBarBrightness: activeTheme.isLight
              ? Brightness.light
              : Brightness.dark,
        );

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle,
          child: Scaffold(
            key: const Key('couple_co_manage_center_page'),
            backgroundColor: activeTheme.canvasBase,
            body: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                SurfaceTextureLayer(theme: activeTheme),
                SafeArea(
                  child: Column(
                    children: <Widget>[
                      _buildTopBar(
                        context,
                        spec,
                        space,
                        activeTheme,
                        isPaired: isPaired,
                      ),
                      Expanded(
                        child: isPaired
                            ? _buildPairedWorkspace(
                                spec,
                                space,
                                activeTheme,
                                pendingCount: pendingCount,
                                unreadCount: unreadCount,
                                sharedTrashCount: sharedTrashCount,
                              )
                            : _buildUnpairedFocusedBody(spec, activeTheme),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _resolvePartnerDisplayName(CoupleSpace space) {
    final String myName = space.me?.displayName.trim() ?? '我';
    final String raw = space.partner?.displayName.trim() ?? '';
    if (raw.isEmpty || (raw == '我' && (myName.isEmpty || myName == '我'))) {
      return 'Ta';
    }
    return raw;
  }

  Widget _buildTopBar(
    BuildContext context,
    AppWindowSpec spec,
    CoupleSpace space,
    AdaptivePhotoTheme activeTheme, {
    required bool isPaired,
  }) {
    final String partnerName = _resolvePartnerDisplayName(space);
    final bool liveConnected = widget.store.hasLiveConnectedPeer;
    final bool compactBar = spec.isCompactHeight;
    final bool hasSideNav = isPaired && spec.useLeftNavRail;
    final String subtitle = isPaired
        ? (hasSideNav
              ? '已与 $partnerName 共管'
              : '已与 $partnerName 共管 · ${space.spaceName}')
        : (widget.store.hasUnreadPartnerUnboundNotice
              ? '对方已解除双人绑定 · 本地回忆完整保留'
              : '仅保存在本机 · 连线后自动同步');
    final double maxPillWidth = spec.width <= 340.0
        ? 96.0
        : math.max(108.0, spec.width * 0.34);
    final String statusPillText = isPaired
        ? (liveConnected ? '已连线' : '等待连线')
        : (spec.width <= 340.0 ? '仅本机' : '仅本机保存');

    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: spec.contentMaxWidth),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            spec.horizontalPadding,
            compactBar ? 6 : 10,
            spec.horizontalPadding,
            compactBar ? 4 : 8,
          ),
          child: Row(
            children: <Widget>[
              if (Navigator.of(context).canPop()) ...<Widget>[
                GalleryBackButton(
                  key: const Key('co_manage_back_btn'),
                  theme: activeTheme,
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '双人共管中心',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.titleStyle(
                        color: activeTheme.textPrimary,
                        fontSize: compactBar ? 18.0 : 20.5,
                      ),
                    ),
                    if (!compactBar)
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: activeTheme.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                flex: 0,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: compactBar ? 38 : 44,
                    maxWidth: maxPillWidth,
                  ),
                  child: ValueListenableBuilder<SyncTransferQueueSnapshot>(
                    valueListenable: widget.store.transferQueueListenable,
                    builder: (pillCtx, queueSnap, _) {
                      final bool showQueueStatus =
                          isPaired &&
                          (queueSnap.isActive || queueSnap.hasFailures);
                      final String pillLabel = showQueueStatus
                          ? (queueSnap.isActive
                                ? '传图 ${queueSnap.formattedProgressLabel}'
                                : '${queueSnap.failedCount} 失败')
                          : statusPillText;
                      return Semantics(
                        button: true,
                        label: showQueueStatus
                            ? '当前进度：$pillLabel，点击查看传输队列明细'
                            : (isPaired
                                  ? '连接状态：$pillLabel，点击查看同步与备份'
                                  : '查看本机保存与同步说明'),
                        child: SpringPressable(
                          key: const Key('co_manage_status_pill'),
                          onTap: showQueueStatus
                              ? () => unawaited(
                                  showSyncTransferQueueSheet(
                                    context,
                                    store: widget.store,
                                    theme: activeTheme,
                                  ),
                                )
                              : (isPaired
                                    ? () => _selectTab(CoupleCoManageTab.sync)
                                    : _openSoloZeroNetworkSheet),
                          borderRadius: 999,
                          child: Center(
                            widthFactor: 1,
                            child: Container(
                              constraints: BoxConstraints(
                                minHeight: compactBar ? 38 : 44,
                              ),
                              padding: EdgeInsets.symmetric(
                                horizontal: spec.width <= 340.0 ? 9 : 12,
                                vertical: compactBar ? 6 : 9,
                              ),
                              decoration: BoxDecoration(
                                color: activeTheme.cardSurfaceBg,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: showQueueStatus && queueSnap.hasFailures
                                      ? activeTheme.accent.withValues(alpha: 0.45)
                                      : activeTheme.cardBorderColor,
                                  width: 0.6,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Container(
                                    width: 7,
                                    height: 7,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: showQueueStatus
                                          ? (queueSnap.isActive
                                                ? activeTheme.successColor
                                                : activeTheme.accent)
                                          : (isPaired
                                                ? (liveConnected
                                                      ? activeTheme.successColor
                                                      : activeTheme.textSecondary
                                                            .withValues(
                                                              alpha: 0.55,
                                                            ))
                                                : activeTheme.successColor
                                                      .withValues(
                                                        alpha: 0.72,
                                                      )),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      pillLabel,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          ThemeTypography.editorialCaptionStyle(
                                            color: activeTheme.textPrimary,
                                            fontSize: 11.6,
                                            fontWeight: FontWeight.w500,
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
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 未配对态极简聚焦火漆配对与扫码加入；仅在用户主动查看「单人 0 外联与同步详情」时提供返回配对条，
  /// 并使用 IndexedStack 保活配对页，避免切看 0 外联审计后丢失 Step 2 邀请码与倒计时。
  Widget _buildUnpairedFocusedBody(
    AppWindowSpec spec,
    AdaptivePhotoTheme activeTheme,
  ) {
    final bool showingSoloSync =
        _allowSoloSyncPreview && _activeTab == CoupleCoManageTab.sync;
    return RepaintBoundary(
      child: IndexedStack(
        index: showingSoloSync ? 1 : 0,
        children: <Widget>[
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: spec.contentMaxWidth),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  spec.horizontalPadding,
                  6,
                  spec.horizontalPadding,
                  0,
                ),
                child: _buildEmbeddedPane(CoupleCoManageTab.space, activeTheme),
              ),
            ),
          ),
          if (_allowSoloSyncPreview ||
              _visitedTabs.contains(CoupleCoManageTab.sync))
            Column(
              children: <Widget>[
                Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: spec.contentMaxWidth),
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        spec.horizontalPadding,
                        2,
                        spec.horizontalPadding,
                        6,
                      ),
                      child: Row(
                        children: <Widget>[
                          Semantics(
                            button: true,
                            label: '返回配对',
                            child: SpringPressable(
                              key: const Key('solo_back_to_pairing_btn'),
                              onTap: () => _selectTab(CoupleCoManageTab.space),
                              borderRadius: 999,
                              child: Container(
                                constraints: const BoxConstraints(
                                  minHeight: 44,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 9,
                                ),
                                decoration: BoxDecoration(
                                  color: activeTheme.controlActiveBg,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Icon(
                                      Icons.arrow_back_rounded,
                                      size: 14,
                                      color: activeTheme.controlActiveFg,
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      '返回配对',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          ThemeTypography.editorialCaptionStyle(
                                            color: activeTheme.controlActiveFg,
                                            fontSize: 11.8,
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              '当前仅保存在本机 · 正在查看同步设置',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.editorialCaptionStyle(
                                color: activeTheme.textSecondary,
                                fontSize: 11.8,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: spec.contentMaxWidth,
                      ),
                      child: Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: spec.horizontalPadding,
                        ),
                        child: _buildEmbeddedPane(
                          CoupleCoManageTab.sync,
                          activeTheme,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            )
          else
            const SizedBox.shrink(),
        ],
      ),
    );
  }

  Widget _buildPairedIndexedStack(AdaptivePhotoTheme activeTheme) {
    _visitedTabs.add(_activeTab);
    return RepaintBoundary(
      child: IndexedStack(
        index: _activeTab.index,
        children: CoupleCoManageTab.values
            .map(
              (tab) => _visitedTabs.contains(tab)
                  ? _buildEmbeddedPane(tab, activeTheme)
                  : const SizedBox.shrink(),
            )
            .toList(growable: false),
      ),
    );
  }

  /// 已配对态：平板横屏采用柔和圆角悬浮二级侧边导航卡 + 右侧工作区；
  /// 平板竖屏与手机端采用顶部轻分段切换条 + 主工作区。
  Widget _buildPairedWorkspace(
    AppWindowSpec spec,
    CoupleSpace space,
    AdaptivePhotoTheme activeTheme, {
    required int pendingCount,
    required int unreadCount,
    required int sharedTrashCount,
  }) {
    if (spec.useLeftNavRail) {
      final double stageW = math.min(spec.width, spec.contentMaxWidth);
      final double navWidth = math
          .min(248.0, stageW * 0.23)
          .clamp(212.0, 248.0);
      return Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: spec.contentMaxWidth),
          child: Padding(
            key: const Key('co_manage_tablet_landscape_workspace'),
            padding: EdgeInsets.fromLTRB(
              spec.horizontalPadding,
              6,
              spec.horizontalPadding,
              14,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SizedBox(
                  key: const Key('split_left_pane_top'),
                  width: navWidth,
                  child: _buildTabletSideNavCard(
                    space,
                    activeTheme,
                    pendingCount: pendingCount,
                    unreadCount: unreadCount,
                    sharedTrashCount: sharedTrashCount,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: KeyedSubtree(
                    key: const Key('split_right_pane_top'),
                    child: _buildPairedIndexedStack(activeTheme),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final bool compactBar = spec.isCompactHeight;
    return Column(
      key: const Key('co_manage_compact_workspace'),
      children: <Widget>[
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: spec.contentMaxWidth),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                spec.horizontalPadding,
                compactBar ? 2 : 4,
                spec.horizontalPadding,
                compactBar ? 4 : 8,
              ),
              child: _buildTopSegmentBar(
                spec,
                activeTheme,
                pendingCount: pendingCount,
                unreadCount: unreadCount,
                sharedTrashCount: sharedTrashCount,
              ),
            ),
          ),
        ),
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: spec.contentMaxWidth),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: spec.horizontalPadding,
                ),
                child: _buildPairedIndexedStack(activeTheme),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTabletSideNavCard(
    CoupleSpace space,
    AdaptivePhotoTheme activeTheme, {
    required int pendingCount,
    required int unreadCount,
    required int sharedTrashCount,
  }) {
    final int deviceCount = space.deviceCount;

    final navSpecs =
        <({
          CoupleCoManageTab tab,
          IconData icon,
          String subtitle,
          String? badge,
        })>[
          (
            tab: CoupleCoManageTab.space,
            icon: Icons.favorite_outline_rounded,
            subtitle: '${space.members.length}/2 位成员 · 管理设备',
            badge: null,
          ),
          (
            tab: CoupleCoManageTab.sync,
            icon: Icons.sync_lock_rounded,
            subtitle: pendingCount > 0
                ? '待同步 $pendingCount 项'
                : (widget.store.hasLiveConnectedPeer ? '实时连线中' : '同 Wi-Fi 自动同步'),
            badge: pendingCount > 0 ? '$pendingCount' : null,
          ),
          (
            tab: CoupleCoManageTab.activity,
            icon: Icons.inbox_outlined,
            subtitle: sharedTrashCount > 0
                ? '动态 $unreadCount · 回收站 $sharedTrashCount'
                : '5 分钟折叠 · 30 天防误删',
            badge: (unreadCount + sharedTrashCount) > 0
                ? '${unreadCount + sharedTrashCount}'
                : null,
          ),
          (
            tab: CoupleCoManageTab.triage,
            icon: Icons.style_outlined,
            subtitle: '背靠背划卡 · 默契精选',
            badge: null,
          ),
        ];

    return OpticalSurfaceCard(
      key: const Key('co_manage_tablet_side_nav'),
      theme: activeTheme,
      borderRadius: 22,
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            decoration: BoxDecoration(
              color: activeTheme.surfaceSecondary.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              children: <Widget>[
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: activeTheme.successColor.withValues(alpha: 0.16),
                  ),
                  child: Icon(
                    Icons.favorite_rounded,
                    size: 16,
                    color: activeTheme.successColor,
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        space.spaceName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.sectionHeadingStyle(
                          color: activeTheme.textPrimary,
                          fontSize: 13.8,
                        ),
                      ),
                      Text(
                        '已配对 · $deviceCount 台设备',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: activeTheme.textSecondary,
                          fontSize: 11.2,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (var i = 0; i < navSpecs.length; i++) ...<Widget>[
                    _SideNavItemTile(
                      itemKey: Key('co_manage_nav_${navSpecs[i].tab.keyName}'),
                      theme: activeTheme,
                      icon: navSpecs[i].icon,
                      title: navSpecs[i].tab.title,
                      subtitle: navSpecs[i].subtitle,
                      badge: navSpecs[i].badge,
                      selected: _activeTab == navSpecs[i].tab,
                      onTap: () => _selectTab(navSpecs[i].tab),
                    ),
                    if (i < navSpecs.length - 1) const SizedBox(height: 8),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: activeTheme.surfaceSecondary.withValues(alpha: 0.36),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.shield_outlined,
                  size: 14,
                  color: activeTheme.accent,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '隐私暗室永不上传',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.monoMetaStyle(
                      color: activeTheme.textSecondary,
                      fontSize: 10.6,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopSegmentBar(
    AppWindowSpec spec,
    AdaptivePhotoTheme activeTheme, {
    required int pendingCount,
    required int unreadCount,
    required int sharedTrashCount,
  }) {
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final bool useFullTitle = spec.isTabletDevice && spec.width >= 880.0;
    final bool useCompactTabletTitle =
        (spec.isTabletDevice && spec.width < 880.0) || spec.isPhoneLandscape;
    final bool hideIconsForNarrowLargeText =
        spec.width <= 360.0 || (spec.width <= 390.0 && textScale >= 1.15);
    final bool compactBar = spec.isCompactHeight;
    final int activityAlertCount = unreadCount + sharedTrashCount;

    final items = <({CoupleCoManageTab tab, IconData icon, int badgeCount})>[
      (
        tab: CoupleCoManageTab.space,
        icon: Icons.favorite_outline_rounded,
        badgeCount: 0,
      ),
      (
        tab: CoupleCoManageTab.sync,
        icon: Icons.sync_lock_rounded,
        badgeCount: pendingCount,
      ),
      (
        tab: CoupleCoManageTab.activity,
        icon: Icons.inbox_outlined,
        badgeCount: activityAlertCount,
      ),
      (
        tab: CoupleCoManageTab.triage,
        icon: Icons.style_outlined,
        badgeCount: 0,
      ),
    ];

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Container(
        key: const Key('co_manage_segment_bar'),
        padding: EdgeInsets.all(compactBar ? 3 : 4),
        decoration: BoxDecoration(
          color: activeTheme.surfaceSecondary.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: activeTheme.cardBorderColor, width: 0.6),
        ),
        child: Row(
          children: items.map((item) {
            final bool selected = _activeTab == item.tab;
            final String label = useFullTitle
                ? item.tab.title
                : (useCompactTabletTitle
                      ? item.tab.compactTabletLabel
                      : item.tab.shortLabel);
            return Expanded(
              child: Semantics(
                button: true,
                selected: selected,
                label: item.badgeCount > 0
                    ? '${item.tab.title}，有 ${item.badgeCount} 条待处理'
                    : item.tab.title,
                child: SpringPressable(
                  key: Key('co_manage_nav_${item.tab.keyName}'),
                  onTap: () => _selectTab(item.tab),
                  borderRadius: 12,
                  child: AnimatedContainer(
                    duration: AppMotion.reduceMotionOf(context)
                        ? Duration.zero
                        : AppMotion.quickSwitch,
                    curve: AppMotion.switchCurve,
                    constraints: BoxConstraints(minHeight: compactBar ? 38 : 44),
                    padding: EdgeInsets.symmetric(
                      horizontal: hideIconsForNarrowLargeText ? 3 : 6,
                      vertical: compactBar ? 6 : 8,
                    ),
                    decoration: BoxDecoration(
                      color: selected
                          ? activeTheme.controlActiveBg
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        if (!hideIconsForNarrowLargeText) ...<Widget>[
                          Icon(
                            item.icon,
                            size: 14.5,
                            color: selected
                                ? activeTheme.controlActiveFg
                                : activeTheme.textSecondary,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.editorialCaptionStyle(
                              color: selected
                                  ? activeTheme.controlActiveFg
                                  : activeTheme.textPrimary,
                              fontSize: useFullTitle
                                  ? 12.2
                                  : (hideIconsForNarrowLargeText ? 11.4 : 11.8),
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                        if (item.badgeCount > 0) ...<Widget>[
                          const SizedBox(width: 3),
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: selected
                                  ? activeTheme.controlActiveFg
                                  : activeTheme.accent,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            );
          }).toList(growable: false),
        ),
      ),
    );
  }

  Widget _buildEmbeddedPane(
    CoupleCoManageTab tab,
    AdaptivePhotoTheme activeTheme,
  ) {
    final bridge = widget.coupleLibraryBridge;
    return switch (tab) {
      CoupleCoManageTab.space => CoupleSpaceHubPage(
        key: _spacePaneKey,
        store: widget.store,
        theme: activeTheme,
        embedded: true,
        coupleLibraryBridge: bridge,
        vaultStore: widget.vaultStore,
        onOpenSyncCenter: () => _selectTab(CoupleCoManageTab.sync),
        onOpenActivityFeed: () => _selectTab(CoupleCoManageTab.activity),
        onOpenMatchTriage: () => _selectTab(CoupleCoManageTab.triage),
        nowMsProvider: widget.nowMsProvider,
      ),
      CoupleCoManageTab.sync => CoupleSyncCenterPage(
        key: _syncPaneKey,
        store: widget.store,
        theme: activeTheme,
        embedded: true,
        coupleLibraryBridge: bridge,
        onConnectLan: widget.onConnectLan,
        onConnectLanWithCandidates: widget.onConnectLanWithCandidates,
        onConnectWebDav: widget.onConnectWebDav,
        onConnectCloud: widget.onConnectCloud,
        webDavTransportFactory: widget.webDavTransportFactory,
        cloudTransportFactory: widget.cloudTransportFactory,
        onOpenPairingHub: () => _selectTab(CoupleCoManageTab.space),
        onAddMyDevice: () => _selectTab(CoupleCoManageTab.space),
      ),
      CoupleCoManageTab.activity => CoupleActivityFeedPage(
        key: _activityPaneKey,
        store: widget.store,
        theme: activeTheme,
        embedded: true,
        bridge: bridge,
        photoThumbnailBuilder: widget.photoThumbnailBuilder,
        onOpenPhoto: widget.onOpenPhoto,
        nowMsProvider: widget.nowMsProvider,
        onRestoreSharedTrashPhoto: bridge == null
            ? null
            : (photoId, {bool protectAsMutualFavorite = false}) =>
                  bridge.restoreSharedTrashedPhoto(
                    photoId,
                    protectAsMutualFavorite: protectAsMutualFavorite,
                  ),
        onPermanentlyDeleteSharedTrashPhoto: bridge == null
            ? null
            : (photoId) => bridge.permanentlyDeleteSharedTrashedPhoto(photoId),
      ),
      CoupleCoManageTab.triage => CoupleMatchTriagePage(
        key: _triagePaneKey,
        store: widget.store,
        theme: activeTheme,
        embedded: true,
        bridge: bridge,
        albumId: widget.albumId,
        albumTitle: widget.albumTitle,
        candidatePhotoIds: widget.candidatePhotoIds,
        photoPreviewBuilder:
            widget.photoPreviewBuilder ?? widget.photoThumbnailBuilder,
        onTrashEliminatedPhotos: bridge == null
            ? null
            : (albumId, photoIds) => bridge.trashTriageEliminatedPhotos(
                albumId: albumId,
                photoIds: photoIds,
              ),
        onCreateMatchedAlbum: widget.onCreateMatchedAlbum,
        onStarMatchedPhotos: widget.onStarMatchedPhotos,
      ),
    };
  }
}

class _SideNavItemTile extends StatelessWidget {
  const _SideNavItemTile({
    required this.itemKey,
    required this.theme,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
    this.badge,
  });

  final Key itemKey;
  final AdaptivePhotoTheme theme;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: badge != null ? '$title，$subtitle，徽标 $badge' : '$title，$subtitle',
      child: SpringPressable(
        key: itemKey,
        onTap: onTap,
        borderRadius: 16,
        child: AnimatedContainer(
          duration: AppMotion.reduceMotionOf(context)
              ? Duration.zero
              : AppMotion.quickSwitch,
          curve: AppMotion.switchCurve,
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 11),
          decoration: BoxDecoration(
            color: selected
                ? theme.controlActiveBg
                : theme.surfaceSecondary.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? Colors.transparent : theme.cardBorderColor,
              width: 0.6,
            ),
          ),
          child: Row(
            children: <Widget>[
              Icon(
                icon,
                size: 18,
                color: selected ? theme.controlActiveFg : theme.accent,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.bodyStyle(
                        color: selected
                            ? theme.controlActiveFg
                            : theme.textPrimary,
                        fontSize: 13.4,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 1.5),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: selected
                            ? theme.controlActiveFg.withValues(alpha: 0.78)
                            : theme.textSecondary,
                        fontSize: 11.0,
                      ),
                    ),
                  ],
                ),
              ),
              if (badge != null) ...<Widget>[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: selected
                        ? theme.controlActiveFg.withValues(alpha: 0.18)
                        : theme.accentSoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    badge!,
                    style: ThemeTypography.monoMetaStyle(
                      color: selected ? theme.controlActiveFg : theme.accent,
                      fontSize: 10.6,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ZeroNetworkBullet extends StatelessWidget {
  const _ZeroNetworkBullet({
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
          child: Icon(icon, size: 16, color: theme.accent),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: ThemeTypography.bodyStyle(
              color: theme.textPrimary,
              fontSize: 12.8,
              height: 1.48,
            ),
          ),
        ),
      ],
    );
  }
}
