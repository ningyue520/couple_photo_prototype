import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../services/haptics_service.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/couple_sync_merge_engine.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';

/// 动态信箱筛选分类。
enum ActivityFeedFilter {
  all('all', '全部'),
  newPhotos('new_photos', '新照片'),
  whispersAndVoice('whispers_voice', '悄悄话与留声'),
  organizeAndDelete('organize_delete', '整理与删除');

  const ActivityFeedFilter(this.keyName, this.label);
  final String keyName;
  final String label;
}

/// 同框动态信箱与共管安全网页签。
enum CoupleSafetyNetSection {
  activityFeed('activity_feed', '同框动态'),
  sharedTrash('shared_trash', '30 天共同回收站'),
  hiddenForMe('hidden_for_me', '仅在我这里隐藏');

  const CoupleSafetyNetSection(this.keyName, this.label);
  final String keyName;
  final String label;
}

/// V11.0 同框动态信箱与共管安全网：
/// - 5 分钟智能折叠聚合缩略图动态卡（按全部 / 新照片 / 悄悄话与留声 / 整理与删除筛选）；
/// - 30 天共同回收站（标注移入人，支持一键救回并设挚爱保护锁）；
/// - 「仅在我这里隐藏」照片管理（对伴侣 100% 无感，随时取消隐藏）。
class CoupleActivityFeedPage extends StatefulWidget {
  const CoupleActivityFeedPage({
    super.key,
    required this.store,
    required this.theme,
    this.initialSection = CoupleSafetyNetSection.activityFeed,
    this.photoThumbnailBuilder,
    this.onOpenPhoto,
    this.nowMsProvider,
    this.embedded = false,
    this.bridge,
    this.onRestoreSharedTrashPhoto,
    this.onPermanentlyDeleteSharedTrashPhoto,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final CoupleSafetyNetSection initialSection;
  final Widget Function(BuildContext context, String photoId)?
  photoThumbnailBuilder;
  final ValueChanged<String>? onOpenPhoto;
  final int Function()? nowMsProvider;
  final bool embedded;
  final CoupleLibraryBridge? bridge;
  final Future<bool> Function(String photoId, {bool protectAsMutualFavorite})?
  onRestoreSharedTrashPhoto;
  final Future<bool> Function(String photoId)?
  onPermanentlyDeleteSharedTrashPhoto;

  @override
  State<CoupleActivityFeedPage> createState() => _CoupleActivityFeedPageState();
}

class _CoupleActivityFeedPageState extends State<CoupleActivityFeedPage> {
  static const int _maxSafeEpochMs = 8640000000000000;

  late CoupleSafetyNetSection _section;
  ActivityFeedFilter _filter = ActivityFeedFilter.all;
  final Set<String> _permanentlyDeletedPhotoIds = <String>{};
  final Set<String> _busyPhotoIds = <String>{};

  int _nowMs() =>
      widget.nowMsProvider?.call() ?? widget.store.currentNowMs();

  @override
  void initState() {
    super.initState();
    _section = widget.initialSection;
  }

  @override
  void didUpdateWidget(covariant CoupleActivityFeedPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      _permanentlyDeletedPhotoIds.clear();
      _busyPhotoIds.clear();
      _filter = ActivityFeedFilter.all;
    }
    if (oldWidget.initialSection != widget.initialSection) {
      _section = widget.initialSection;
    }
  }

  String _memberDisplayName(String memberId) {
    if (memberId == widget.store.myMemberId) {
      return widget.store.space.me?.displayName ?? '我';
    }
    final found = widget.store.space.findMember(memberId);
    if (found != null && found.displayName.trim().isNotEmpty) {
      return found.displayName;
    }
    return widget.store.space.partner?.displayName ?? 'Ta';
  }

  bool _matchesFilter(CoupleActivityEvent event) {
    return switch (_filter) {
      ActivityFeedFilter.all => true,
      ActivityFeedFilter.newPhotos =>
        event.kind == CoupleActivityKind.photoAdded ||
            event.kind == CoupleActivityKind.photoUpdated ||
            event.kind == CoupleActivityKind.surpriseRevealed,
      ActivityFeedFilter.whispersAndVoice =>
        event.kind == CoupleActivityKind.diaryEntryAdded ||
            event.kind == CoupleActivityKind.voiceNoteAdded ||
            event.kind == CoupleActivityKind.receiptAcked ||
            event.kind == CoupleActivityKind.pinNoteAdded ||
            event.kind == CoupleActivityKind.dualHeartUpdated ||
            event.kind == CoupleActivityKind.bucketNoteAdded ||
            event.kind == CoupleActivityKind.capsuleDelivered,
      ActivityFeedFilter.organizeAndDelete =>
        event.kind == CoupleActivityKind.photoTrashed ||
            event.kind == CoupleActivityKind.photoRestored ||
            event.kind == CoupleActivityKind.coTriageVoted ||
            event.kind == CoupleActivityKind.albumModeChanged ||
            event.kind == CoupleActivityKind.deviceJoined ||
            event.kind == CoupleActivityKind.spaceUnbound,
    };
  }

  List<SharedTrashEntry> _computeActiveTrashEntries(int nowMs) {
    final myId = widget.store.myMemberId;
    final list = widget.store.mergeEngine.trashBin.values.where((e) {
      if (e.isRestored ||
          e.isExpiredAt(nowMs) ||
          _permanentlyDeletedPhotoIds.contains(e.photoId)) {
        return false;
      }
      final canonical = widget.store.mergeEngine.resolveCanonicalPhotoId(
        e.photoId,
      );
      if (_permanentlyDeletedPhotoIds.contains(canonical)) {
        return false;
      }
      final photo = widget.store.mergeEngine.photos[canonical];
      if (photo != null &&
          photo.isTrashed &&
          photo.hiddenByMemberIds.contains(myId)) {
        return false;
      }
      return true;
    }).toList();
    list.sort((a, b) => b.deletedAtMs.compareTo(a.deletedAtMs));
    return list;
  }

  List<SyncPhotoRecord> _computeHiddenPhotos() {
    final myId = widget.store.myMemberId;
    final list = widget.store.mergeEngine.photos.values
        .where((p) => !p.isTrashed && p.hiddenByMemberIds.contains(myId))
        .toList();
    list.sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    return list;
  }

  void _handleOpenPhotoThumbnail(
    String photoId, {
    bool isTrashSection = false,
    bool isHiddenSection = false,
  }) {
    final canonical = widget.store.mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = widget.store.mergeEngine.photos[canonical];
    final trashEntry = widget.store.mergeEngine.trashBin[canonical];
    final myId = widget.store.myMemberId;

    if (isTrashSection ||
        photo?.isTrashed == true ||
        (trashEntry != null && !trashEntry.isRestored)) {
      GlassToast.show(
        context,
        '该照片正暂存于 30 天共同回收站，还原后即可回相册查看大图',
        theme: widget.theme,
        icon: Icons.restore_from_trash_rounded,
      );
      return;
    }
    if (isHiddenSection ||
        (photo != null && photo.hiddenByMemberIds.contains(myId))) {
      GlassToast.show(
        context,
        '该照片已设为「仅在我这里隐藏」，取消隐藏后即可查看大图',
        theme: widget.theme,
        icon: Icons.visibility_off_outlined,
      );
      return;
    }
    final openCb = widget.onOpenPhoto;
    if (openCb == null) {
      GlassToast.show(
        context,
        '请在完整相册视图中打开照片详情',
        theme: widget.theme,
        icon: Icons.photo_outlined,
      );
      return;
    }
    openCb(photoId);
  }

  Future<void> _restorePhoto(
    SharedTrashEntry entry, {
    required bool enableFavoriteLock,
  }) async {
    if (_busyPhotoIds.contains(entry.photoId)) return;
    setState(() => _busyPhotoIds.add(entry.photoId));
    unawaited(
      HapticsService.instance.trigger(
        enableFavoriteLock ? HapticCue.sparkleCharge : HapticCue.lightTap,
      ),
    );
    try {
      bool restoredOk = false;
      if (widget.onRestoreSharedTrashPhoto != null) {
        restoredOk = await widget.onRestoreSharedTrashPhoto!(
          entry.photoId,
          protectAsMutualFavorite: enableFavoriteLock,
        );
      } else if (widget.bridge != null) {
        restoredOk = await widget.bridge!.restoreSharedTrashedPhoto(
          entry.photoId,
          protectAsMutualFavorite: enableFavoriteLock,
        );
      } else {
        final MergeApplyResult res = await widget.store.restoreTrashedPhoto(
          entry.photoId,
        );
        restoredOk = res.didMutateState;
        if (restoredOk && enableFavoriteLock) {
          await widget.store.toggleDualHeart(
            photoId: entry.photoId,
            liked: true,
          );
        }
      }
      if (!mounted) return;
      if (!restoredOk) {
        GlassToast.show(
          context,
          '该照片可能已还原或超过有效期，请刷新确认',
          theme: widget.theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      final String toastMsg;
      if (!enableFavoriteLock) {
        toastMsg = '照片已还原至原相册';
      } else {
        final DualHeartState heartState = widget.store.dualHeartStateOf(
          entry.photoId,
        );
        toastMsg = heartState == DualHeartState.mutual
            ? '已救回照片并开启双人挚爱防误删保护锁'
            : '已救回照片并为你点亮心动，双方均点亮后将自动开启双人防误删锁';
      }
      GlassToast.show(
        context,
        toastMsg,
        theme: widget.theme,
        icon: enableFavoriteLock
            ? Icons.shield_outlined
            : Icons.restore_from_trash_rounded,
      );
    } on SyncSecurityViolationException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '还原请求安全校验未通过，请稍后重试',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '还原照片失败，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _busyPhotoIds.remove(entry.photoId));
      }
    }
  }

  Future<void> _confirmPermanentlyDeletePhoto(SharedTrashEntry entry) async {
    if (_busyPhotoIds.contains(entry.photoId)) return;
    // 无本地图库桥接与彻底删除回调时，绝不伪造删除或误用 hidePhotoForMeOnly 隐藏
    if (widget.onPermanentlyDeleteSharedTrashPhoto == null &&
        widget.bridge == null) {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
      GlassToast.show(
        context,
        '请在完整相册视图执行彻底删除',
        theme: widget.theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }

    setState(() => _busyPhotoIds.add(entry.photoId));
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    try {
      final theme = widget.theme;
      final String canonicalPhotoId = widget.store.mergeEngine
          .resolveCanonicalPhotoId(entry.photoId);
      final photo =
          widget.store.mergeEngine.photos[canonicalPhotoId] ??
          widget.store.mergeEngine.photos[entry.photoId];
      final title = photo?.caption.trim().isNotEmpty == true
          ? photo!.caption
          : '照片 ${entry.photoId}';
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dCtx) {
          return AlertDialog(
            key: const Key('shared_trash_purge_confirm_dialog'),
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
                Icon(
                  Icons.delete_forever_outlined,
                  size: 20,
                  color: theme.dangerColor,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '彻底删除这张照片？',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Text(
                '「$title」将从本机 30 天共同回收站永久清除且无法再还原。若对方尚未清除，伴侣端仍会安全保留其副本。',
                style: ThemeTypography.bodyStyle(
                  color: theme.textSecondary,
                  fontSize: 13.4,
                  height: 1.5,
                ),
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () {
                  if (ModalRoute.of(dCtx)?.isCurrent == true) {
                    Navigator.of(dCtx).pop(false);
                  }
                },
                child: Text(
                  '先留着',
                  style: TextStyle(color: theme.textSecondary),
                ),
              ),
              TextButton(
                key: const Key('shared_trash_purge_confirm_btn'),
                onPressed: () {
                  if (ModalRoute.of(dCtx)?.isCurrent == true) {
                    Navigator.of(dCtx).pop(true);
                  }
                },
                child: Text(
                  '确认彻底删除',
                  style: TextStyle(
                    color: theme.dangerColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          );
        },
      );
      if (!mounted || confirmed != true) return;

      unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
      final bool ok;
      if (widget.onPermanentlyDeleteSharedTrashPhoto != null) {
        ok = await widget.onPermanentlyDeleteSharedTrashPhoto!(entry.photoId);
      } else {
        ok = await widget.bridge!.permanentlyDeleteSharedTrashedPhoto(
          entry.photoId,
        );
      }
      if (!mounted) return;
      if (ok) {
        setState(() {
          _permanentlyDeletedPhotoIds.add(entry.photoId);
        });
        GlassToast.show(
          context,
          '已从本机回收站彻底删除',
          theme: widget.theme,
          icon: Icons.delete_sweep_outlined,
        );
      } else {
        GlassToast.show(
          context,
          '彻底删除失败，请稍后重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '彻底删除失败，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _busyPhotoIds.remove(entry.photoId));
      }
    }
  }

  Future<void> _unhidePhoto(SyncPhotoRecord photo) async {
    if (_busyPhotoIds.contains(photo.photoId)) return;
    setState(() => _busyPhotoIds.add(photo.photoId));
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    try {
      final canonical = widget.store.mergeEngine.resolveCanonicalPhotoId(
        photo.photoId,
      );
      final myId = widget.store.myMemberId;
      final bridge = widget.bridge;
      bool didMutate = false;
      if (bridge != null) {
        final wasHiddenInBridge =
            bridge.hiddenForMePhotoIds.contains(photo.photoId) ||
            bridge.hiddenForMePhotoIds.contains(canonical);
        final wasHiddenInEngine =
            widget.store.mergeEngine.photos[canonical]?.hiddenByMemberIds
                .contains(myId) ==
            true;
        var resolvedAlbumId = photo.albumId.trim();
        if (resolvedAlbumId.isEmpty) {
          for (final album in bridge.libraryStore.albums) {
            if (album.photos.any(
              (p) => p.id == photo.photoId || p.id == canonical,
            )) {
              resolvedAlbumId = album.albumId;
              break;
            }
          }
        }
        // P1-3: 统一走 CoupleLibraryBridge.hidePhotoForMeOnly(hidden: false) 同步移除本地 _hiddenForMePhotoIds 缓存。
        await bridge.hidePhotoForMeOnly(
          albumId: resolvedAlbumId,
          photoId: photo.photoId,
          hidden: false,
        );
        final stillHiddenInEngine =
            widget.store.mergeEngine.photos[canonical]?.hiddenByMemberIds
                .contains(myId) ==
            true;
        if (stillHiddenInEngine) {
          final fallbackRes = await widget.store.hidePhotoForMeOnly(
            photoId: photo.photoId,
            hidden: false,
          );
          didMutate =
              wasHiddenInBridge || wasHiddenInEngine || fallbackRes.didMutateState;
        } else {
          didMutate = wasHiddenInBridge || wasHiddenInEngine;
        }
      } else {
        final MergeApplyResult res = await widget.store.hidePhotoForMeOnly(
          photoId: photo.photoId,
          hidden: false,
        );
        didMutate = res.didMutateState;
      }
      if (!mounted) return;
      if (!didMutate) {
        GlassToast.show(
          context,
          '该照片已处于可见状态',
          theme: widget.theme,
          icon: Icons.visibility_outlined,
        );
        return;
      }
      GlassToast.show(
        context,
        '已取消隐藏，照片重新回到你的相册视野',
        theme: widget.theme,
        icon: Icons.visibility_outlined,
      );
    } on SyncSecurityViolationException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '取消隐藏校验未通过，请稍后重试',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '取消隐藏失败，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _busyPhotoIds.remove(photo.photoId));
      }
    }
  }

  String _formatRelativeTime(int atMs, int nowMs) {
    if (atMs <= 0 || atMs > _maxSafeEpochMs) return '刚刚';
    final safeNowMs = nowMs.clamp(0, _maxSafeEpochMs);
    final diffMs = safeNowMs - atMs;
    if (diffMs < -60 * 1000) {
      // 远端设备时钟超前时显示准确日期，不误显「刚刚」
      final dt = DateTime.fromMillisecondsSinceEpoch(atMs);
      final nowDt = DateTime.fromMillisecondsSinceEpoch(safeNowMs);
      if (dt.year != nowDt.year) {
        return '${dt.year}.${dt.month.toString().padLeft(2, '0')}.${dt.day.toString().padLeft(2, '0')}';
      }
      return '${dt.month.toString().padLeft(2, '0')}.${dt.day.toString().padLeft(2, '0')}';
    }
    if (diffMs < 60 * 1000) return '刚刚';
    if (diffMs < 60 * 60 * 1000) return '${diffMs ~/ (60 * 1000)} 分钟前';
    if (diffMs < 24 * 60 * 60 * 1000) return '${diffMs ~/ (60 * 60 * 1000)} 小时前';
    final dt = DateTime.fromMillisecondsSinceEpoch(atMs);
    final nowDt = DateTime.fromMillisecondsSinceEpoch(safeNowMs);
    if (dt.year != nowDt.year) {
      return '${dt.year}.${dt.month.toString().padLeft(2, '0')}.${dt.day.toString().padLeft(2, '0')}';
    }
    return '${dt.month.toString().padLeft(2, '0')}.${dt.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppWindowSpec.of(context);

    return AnimatedBuilder(
      animation: widget.store,
      builder: (context, _) {
        final int nowMs = _nowMs();
        // build() 顶层单次获取聚合动态、未读数、有效回收站与隐藏列表并统一下传
        final List<CoupleActivityEvent> allEvents =
            widget.store.aggregatedActivities;
        final int unreadCount = widget.store.unreadActivityCount;
        final List<SharedTrashEntry> trashEntries = _computeActiveTrashEntries(
          nowMs,
        );
        final List<SyncPhotoRecord> hiddenPhotos = _computeHiddenPhotos();

        final Widget bodyContent = LayoutBuilder(
          builder: (context, constraints) {
            final bool isTwoPane = widget.embedded
                ? (!spec.useLeftNavRail &&
                      spec.isTabletDevice &&
                      !spec.isCompactHeight &&
                      constraints.maxWidth >= 860.0)
                : (spec.useLeftNavRail && !spec.isCompactHeight);
            return isTwoPane
                ? _buildTabletTwoPane(
                    spec,
                    nowMs: nowMs,
                    allEvents: allEvents,
                    unreadCount: unreadCount,
                    trashEntries: trashEntries,
                    hiddenPhotos: hiddenPhotos,
                  )
                : _buildPhoneLayout(
                    spec,
                    nowMs: nowMs,
                    allEvents: allEvents,
                    unreadCount: unreadCount,
                    trashEntries: trashEntries,
                    hiddenPhotos: hiddenPhotos,
                  );
          },
        );

        if (widget.embedded) {
          return bodyContent;
        }

        final SystemUiOverlayStyle overlayStyle = SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: widget.theme.statusBarIconBrightness,
          statusBarBrightness: widget.theme.isLight
              ? Brightness.light
              : Brightness.dark,
        );

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle,
          child: Scaffold(
            backgroundColor: widget.theme.canvasBase,
            body: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                SurfaceTextureLayer(theme: widget.theme),
                SafeArea(
                  child: Column(
                    children: <Widget>[
                      _buildTopBar(context, spec, unreadCount: unreadCount),
                      Expanded(child: bodyContent),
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

  Widget _buildTopBar(
    BuildContext context,
    AppWindowSpec spec, {
    required int unreadCount,
  }) {
    final bool isNarrow = spec.width < 360.0;
    final double topMaxW = spec.isPhoneLandscape ? 560.0 : spec.contentMaxWidth;
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final bool hasMarkAllBtn =
        _section == CoupleSafetyNetSection.activityFeed && unreadCount > 0;
    final bool stackActionBelow =
        hasMarkAllBtn && (spec.width <= 360.0 && textScale >= 1.35);

    Widget buildMarkAllReadBtn() {
      return clampResponsiveTextScale(
        context: context,
        maxScale: 1.15,
        child: Semantics(
          button: true,
          label: '将全部 $unreadCount 条动态标为已阅',
          child: SpringPressable(
            key: const Key('activity_mark_all_read_btn'),
            onTap: () {
              unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
              widget.store.markAllActivitiesRead();
              GlassToast.show(
                context,
                '已将 $unreadCount 条动态标为已阅',
                theme: widget.theme,
                icon: Icons.done_all_rounded,
              );
            },
            borderRadius: 999,
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: widget.theme.cardSurfaceBg,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: widget.theme.cardBorderColor,
                  width: 0.6,
                ),
              ),
              child: Text(
                '全部已阅',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textPrimary,
                  fontSize: 11.8,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return AppResponsiveStage(
      spec: spec,
      maxWidth: topMaxW,
      topPadding: spec.isCompactHeight ? 6 : 10,
      bottomPadding: spec.isCompactHeight ? 4 : 8,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              if (Navigator.of(context).canPop()) ...<Widget>[
                GalleryBackButton(theme: widget.theme),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '同框动态与共管安全网',
                      maxLines: textScale >= 1.35 ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.titleStyle(
                        color: widget.theme.textPrimary,
                        fontSize: isNarrow ? 18.0 : 20.5,
                      ),
                    ),
                    Text(
                      '5 分钟智能折叠不刷屏 · 30 天回收站防误删',
                      maxLines: textScale >= 1.35 ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: isNarrow ? 11.2 : 12,
                      ),
                    ),
                  ],
                ),
              ),
              if (hasMarkAllBtn && !stackActionBelow) ...<Widget>[
                const SizedBox(width: 8),
                Flexible(flex: 0, child: buildMarkAllReadBtn()),
              ],
            ],
          ),
          if (stackActionBelow) ...<Widget>[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: buildMarkAllReadBtn(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPhoneLayout(
    AppWindowSpec spec, {
    required int nowMs,
    required List<CoupleActivityEvent> allEvents,
    required int unreadCount,
    required List<SharedTrashEntry> trashEntries,
    required List<SyncPhotoRecord> hiddenPhotos,
  }) {
    final double maxW = spec.isPhoneLandscape ? 560.0 : spec.contentMaxWidth;
    final bool constrainPortrait = !widget.embedded && maxW.isFinite;
    final Widget layout = Column(
      key: const Key('activity_feed_phone_layout'),
      children: <Widget>[
        Padding(
          padding: widget.embedded
              ? const EdgeInsets.fromLTRB(0, 0, 0, 4)
              : EdgeInsets.symmetric(
                  horizontal: spec.horizontalPadding,
                  vertical: 6,
                ),
          child: LayoutBuilder(
            builder: (tabCtx, tabConstraints) {
              final double textScale = MediaQuery.textScalerOf(
                tabCtx,
              ).scale(1.0);
              final bool wrapTabs =
                  (tabConstraints.maxWidth < 360.0 && textScale >= 1.35) ||
                  (tabConstraints.maxWidth < 420.0 && textScale >= 1.65);

              Widget buildSectionTab(CoupleSafetyNetSection sec) {
                final selected = _section == sec;
                final count = _countForSection(
                  sec,
                  allEvents: allEvents,
                  trashEntries: trashEntries,
                  hiddenPhotos: hiddenPhotos,
                );
                final label = count > 0
                    ? '${_shortSectionLabel(sec)} $count'
                    : _shortSectionLabel(sec);
                return clampResponsiveTextScale(
                  context: tabCtx,
                  maxScale: 1.15,
                  child: Semantics(
                    button: true,
                    selected: selected,
                    label: '${sec.label}，$count 项',
                    child: SpringPressable(
                      key: Key('safety_tab_${sec.keyName}'),
                      onTap: () {
                        unawaited(
                          HapticsService.instance.trigger(
                            HapticCue.glassSwitch,
                          ),
                        );
                        setState(() => _section = sec);
                      },
                      borderRadius: widget.embedded ? 10 : 12,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 44),
                        alignment: Alignment.center,
                        padding: EdgeInsets.symmetric(
                          horizontal: wrapTabs ? 12 : 4,
                          vertical: 8,
                        ),
                        decoration: widget.embedded
                            ? BoxDecoration(
                                color: selected
                                    ? widget.theme.accentSoft
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(10),
                                border: Border(
                                  bottom: BorderSide(
                                    color: selected
                                        ? widget.theme.accent
                                        : widget.theme.cardBorderColor,
                                    width: selected ? 1.8 : 0.6,
                                  ),
                                ),
                              )
                            : BoxDecoration(
                                color: selected
                                    ? widget.theme.controlActiveBg
                                    : widget.theme.cardSurfaceBg,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: selected
                                      ? Colors.transparent
                                      : widget.theme.cardBorderColor,
                                  width: 0.6,
                                ),
                              ),
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.embedded
                                ? (selected
                                      ? widget.theme.accent
                                      : widget.theme.textSecondary)
                                : (selected
                                      ? widget.theme.controlActiveFg
                                      : widget.theme.textPrimary),
                            fontSize: 12,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }

              if (wrapTabs) {
                return Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: CoupleSafetyNetSection.values
                        .map(buildSectionTab)
                        .toList(growable: false),
                  ),
                );
              }

              return Row(
                children: CoupleSafetyNetSection.values.map((sec) {
                  return Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(
                        right: sec == CoupleSafetyNetSection.values.last
                            ? 0
                            : (spec.width < 360 ? 6 : 8),
                      ),
                      child: buildSectionTab(sec),
                    ),
                  );
                }).toList(growable: false),
              );
            },
          ),
        ),
        Expanded(
          child: _buildActiveSectionBody(
            spec,
            isWide: spec.isTabletDevice,
            nowMs: nowMs,
            allEvents: allEvents,
            unreadCount: unreadCount,
            trashEntries: trashEntries,
            hiddenPhotos: hiddenPhotos,
          ),
        ),
      ],
    );

    if (!constrainPortrait) return layout;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxW),
        child: layout,
      ),
    );
  }

  Widget _buildTabletTwoPane(
    AppWindowSpec spec, {
    required int nowMs,
    required List<CoupleActivityEvent> allEvents,
    required int unreadCount,
    required List<SharedTrashEntry> trashEntries,
    required List<SyncPhotoRecord> hiddenPhotos,
  }) {
    final double leftPaneWidth = widget.embedded ? 232.0 : 280.0;
    final Widget paneRow = Row(
      key: const Key('activity_feed_tablet_two_pane'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
          SizedBox(
            key: const Key('split_left_pane_top'),
            width: leftPaneWidth,
            child: SingleChildScrollView(
              key: const PageStorageKey<String>('activity_left_pane_scroll'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  OpticalSurfaceCard(
                    theme: widget.theme,
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: CoupleSafetyNetSection.values.map((sec) {
                        final selected = _section == sec;
                        final count = _countForSection(
                          sec,
                          allEvents: allEvents,
                          trashEntries: trashEntries,
                          hiddenPhotos: hiddenPhotos,
                        );
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Semantics(
                            button: true,
                            selected: selected,
                            label: '${sec.label}，$count 项',
                            child: SpringPressable(
                              key: Key('safety_tab_${sec.keyName}'),
                              onTap: () {
                                unawaited(
                                  HapticsService.instance.trigger(
                                    HapticCue.glassSwitch,
                                  ),
                                );
                                setState(() => _section = sec);
                              },
                              borderRadius: 14,
                              child: Container(
                                constraints: const BoxConstraints(
                                  minHeight: 44,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 11,
                                ),
                                decoration: BoxDecoration(
                                  color: selected
                                      ? widget.theme.controlActiveBg
                                      : widget.theme.surfaceSecondary
                                            .withValues(alpha: 0.45),
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Row(
                                  children: <Widget>[
                                    Icon(
                                      _iconForSection(sec),
                                      size: 17,
                                      color: selected
                                          ? widget.theme.controlActiveFg
                                          : widget.theme.accent,
                                    ),
                                    const SizedBox(width: 9),
                                    Expanded(
                                      child: Text(
                                        sec.label,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: ThemeTypography.bodyStyle(
                                          color: selected
                                              ? widget.theme.controlActiveFg
                                              : widget.theme.textPrimary,
                                          fontSize: 13.5,
                                          fontWeight: selected
                                              ? FontWeight.w600
                                              : FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      '$count',
                                      style: ThemeTypography.monoMetaStyle(
                                        color: selected
                                            ? widget.theme.controlActiveFg
                                            : widget.theme.textSecondary,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      }).toList(growable: false),
                    ),
                  ),
                  const SizedBox(height: 14),
                  OpticalSurfaceCard(
                    theme: widget.theme,
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '共管安全网契约',
                          style: ThemeTypography.sectionHeadingStyle(
                            color: widget.theme.textPrimary,
                            fontSize: 14.5,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '• 5 分钟内连续批量操作自动折叠为一张缩略图动态卡，零红点干扰。\n'
                          '• 任意删除先入 30 天共同回收站，标明移入人，支持一键救回并点亮挚爱保护。\n'
                          '• 「仅在我这里隐藏」为对方保留全部珍藏，温和不伤感情。',
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.theme.textSecondary,
                            fontSize: 12,
                            height: 1.55,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: KeyedSubtree(
              key: const Key('split_right_pane_top'),
              child: _buildActiveSectionBody(
                spec,
                isWide: true,
                nowMs: nowMs,
                allEvents: allEvents,
                unreadCount: unreadCount,
                trashEntries: trashEntries,
                hiddenPhotos: hiddenPhotos,
              ),
            ),
          ),
        ],
      );
    if (widget.embedded) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(0, 4, 0, 12),
        child: paneRow,
      );
    }
    return AppResponsiveStage(
      spec: spec,
      topPadding: 8,
      bottomPadding: 20,
      child: paneRow,
    );
  }

  Widget _buildActiveSectionBody(
    AppWindowSpec spec, {
    required bool isWide,
    required int nowMs,
    required List<CoupleActivityEvent> allEvents,
    required int unreadCount,
    required List<SharedTrashEntry> trashEntries,
    required List<SyncPhotoRecord> hiddenPhotos,
  }) {
    return switch (_section) {
      CoupleSafetyNetSection.activityFeed => _buildActivityFeedBody(
        spec,
        nowMs: nowMs,
        allEvents: allEvents,
        unreadCount: unreadCount,
      ),
      CoupleSafetyNetSection.sharedTrash => _buildSharedTrashBody(
        spec,
        isWide: isWide,
        nowMs: nowMs,
        entries: trashEntries,
      ),
      CoupleSafetyNetSection.hiddenForMe => _buildHiddenForMeBody(
        spec,
        isWide: isWide,
        photos: hiddenPhotos,
      ),
    };
  }

  Widget _buildActivityFeedBody(
    AppWindowSpec spec, {
    required int nowMs,
    required List<CoupleActivityEvent> allEvents,
    required int unreadCount,
  }) {
    final filtered = allEvents.where(_matchesFilter).toList(growable: false);
    final bool isFilterEmpty =
        filtered.isEmpty &&
        _filter != ActivityFeedFilter.all &&
        allEvents.isNotEmpty;
    final double hPad = isWidePadding(spec);

    Widget buildFilterScrollRow() {
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: ActivityFeedFilter.values.map((f) {
            final selected = _filter == f;
            return Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Semantics(
                button: true,
                selected: selected,
                label: '筛选动态：${f.label}',
                child: SpringPressable(
                  key: Key('activity_filter_${f.keyName}'),
                  onTap: () {
                    unawaited(
                      HapticsService.instance.trigger(HapticCue.lightTap),
                    );
                    setState(() => _filter = f);
                  },
                  borderRadius: 999,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 44),
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: selected
                              ? widget.theme.accentSoft
                              : widget.theme.cardSurfaceBg,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: selected
                                ? widget.theme.accent
                                : widget.theme.cardBorderColor,
                            width: selected ? 0.9 : 0.6,
                          ),
                        ),
                        child: Text(
                          f.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: selected
                                ? widget.theme.accent
                                : widget.theme.textSecondary,
                            fontSize: 12.2,
                            fontWeight: selected
                                ? FontWeight.w600
                                : FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          }).toList(growable: false),
        ),
      );
    }

    Widget buildEmbeddedMarkAllReadBtn() {
      return clampResponsiveTextScale(
        context: context,
        maxScale: 1.15,
        child: Semantics(
          button: true,
          label: '将全部 $unreadCount 条动态标为已阅',
          child: SpringPressable(
            key: const Key('activity_mark_all_read_btn'),
            onTap: () {
              unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
              widget.store.markAllActivitiesRead();
              GlassToast.show(
                context,
                '已将 $unreadCount 条动态标为已阅',
                theme: widget.theme,
                icon: Icons.done_all_rounded,
              );
            },
            borderRadius: 999,
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: widget.theme.cardSurfaceBg,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: widget.theme.cardBorderColor,
                  width: 0.6,
                ),
              ),
              child: Text(
                '全部已阅 $unreadCount',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textPrimary,
                  fontSize: 11.8,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final double availW = constraints.maxWidth - hPad * 2;
        final bool capFeedWidth = availW > 780.0;
        final bool stackReadBtn =
            widget.embedded && unreadCount > 0 && availW < 420.0;

        Widget wrapFeedWidth(Widget child) {
          if (!capFeedWidth) return child;
          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 780.0),
              child: child,
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 8),
              child: wrapFeedWidth(
                stackReadBtn
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          buildFilterScrollRow(),
                          const SizedBox(height: 6),
                          Align(
                            alignment: Alignment.centerRight,
                            child: buildEmbeddedMarkAllReadBtn(),
                          ),
                        ],
                      )
                    : Row(
                        children: <Widget>[
                          Expanded(child: buildFilterScrollRow()),
                          if (widget.embedded && unreadCount > 0) ...<Widget>[
                            const SizedBox(width: 8),
                            buildEmbeddedMarkAllReadBtn(),
                          ],
                        ],
                      ),
              ),
            ),
            Expanded(
              child: filtered.isEmpty
                  ? Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 20,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            GalleryEmptyState(
                              theme: widget.theme,
                              illustration:
                                  GalleryEmptyIllustration.timelineSpark,
                              title: isFilterEmpty
                                  ? '「${_filter.label}」暂无动态'
                                  : '信箱静谧如初',
                              subtitle: isFilterEmpty
                                  ? '其他分类下共有 ${allEvents.length} 条记录，点击下方可一键回到全部视图'
                                  : '双方的新照片、交换日记与整理动态会在 5 分钟窗口内智能折叠汇总于此',
                              privacyBadgeLabel: widget.store.isPaired
                                  ? '双人端到端加密 · 仅你们可见'
                                  : '仅存本机 · 未配对',
                            ),
                            if (isFilterEmpty) ...<Widget>[
                              const SizedBox(height: 14),
                              Semantics(
                                button: true,
                                label: '查看全部动态',
                                child: SpringPressable(
                                  key: const Key(
                                    'activity_filter_reset_all_btn',
                                  ),
                                  onTap: () {
                                    unawaited(
                                      HapticsService.instance.trigger(
                                        HapticCue.lightTap,
                                      ),
                                    );
                                    setState(
                                      () => _filter = ActivityFeedFilter.all,
                                    );
                                  },
                                  borderRadius: 999,
                                  child: Container(
                                    constraints: const BoxConstraints(
                                      minHeight: 44,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 18,
                                      vertical: 10,
                                    ),
                                    decoration: BoxDecoration(
                                      color: widget.theme.controlActiveBg,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      '查看全部动态',
                                      style:
                                          ThemeTypography.editorialCaptionStyle(
                                            color: widget.theme.controlActiveFg,
                                            fontSize: 12.6,
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    )
                  : ListView.separated(
                      key: const Key('activity_feed_list'),
                      padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 28),
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (context, index) => wrapFeedWidth(
                        _buildAggregatedActivityCard(
                          filtered[index],
                          nowMs: nowMs,
                        ),
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildAggregatedActivityCard(
    CoupleActivityEvent event, {
    required int nowMs,
  }) {
    final actor = _memberDisplayName(event.actorMemberId);
    final isMine = event.actorMemberId == widget.store.myMemberId;
    final photoIds = event.targetPhotoIds;
    final displayIds = photoIds.take(4).toList(growable: false);

    return OpticalSurfaceCard(
      key: Key('activity_card_${event.eventId}'),
      theme: widget.theme,
      borderColor: !event.isRead
          ? widget.theme.accent.withValues(alpha: 0.45)
          : widget.theme.cardBorderColor,
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          LayoutBuilder(
            builder: (headerCtx, headerConstraints) {
              final double textScale = MediaQuery.textScalerOf(
                headerCtx,
              ).scale(1.0);
              final bool wrapHeaderMeta =
                  (headerConstraints.maxWidth < 320.0 && textScale >= 1.35) ||
                  (headerConstraints.maxWidth < 380.0 && textScale >= 1.65);

              final Widget titleRow = Row(
                children: <Widget>[
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isMine
                          ? widget.theme.roseInk
                          : widget.theme.accent,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '$actor · ${event.kind.label}',
                      maxLines: wrapHeaderMeta ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 14.5,
                      ),
                    ),
                  ),
                ],
              );

              final Widget? mergedBadge = event.mergedCount > 1
                  ? Container(
                      key: Key('activity_merged_badge_${event.eventId}'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: widget.theme.accentSoft,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '×${event.mergedCount}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.monoMetaStyle(
                          color: widget.theme.accent,
                          fontSize: 11.2,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    )
                  : null;

              final Widget timeLabel = Text(
                _formatRelativeTime(event.lastAtMs, nowMs),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.monoMetaStyle(
                  color: widget.theme.textSecondary,
                  fontSize: 11,
                ),
              );

              if (wrapHeaderMeta) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    titleRow,
                    const SizedBox(height: 4),
                    Padding(
                      padding: const EdgeInsets.only(left: 17),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          ?mergedBadge,
                          timeLabel,
                        ],
                      ),
                    ),
                  ],
                );
              }

              return Row(
                children: <Widget>[
                  Expanded(child: titleRow),
                  if (mergedBadge != null) ...<Widget>[
                    const SizedBox(width: 6),
                    mergedBadge,
                    const SizedBox(width: 8),
                  ] else
                    const SizedBox(width: 8),
                  Flexible(flex: 0, child: timeLabel),
                ],
              );
            },
          ),
          const SizedBox(height: 6),
          Text(
            event.summaryText.isNotEmpty
                ? event.summaryText
                : '${event.kind.label}（共 ${event.mergedCount} 项）',
            style: ThemeTypography.bodyStyle(
              color: widget.theme.textSecondary,
              fontSize: 13.4,
            ),
          ),
          if (displayIds.isNotEmpty) ...<Widget>[
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, constraints) {
                const double gap = 8.0;
                final double maxTile =
                    (constraints.maxWidth - gap * 3) / 4.0;
                final double tileSize = maxTile.clamp(44.0, 60.0);
                return Row(
                  children: List<Widget>.generate(displayIds.length, (i) {
                    final pid = displayIds[i];
                    final extraCount =
                        (i == displayIds.length - 1 && photoIds.length > 4)
                        ? photoIds.length - 4
                        : 0;
                    return Padding(
                      padding: EdgeInsets.only(
                        right: i == displayIds.length - 1 ? 0 : gap,
                      ),
                      child: Semantics(
                        button: widget.onOpenPhoto != null,
                        label: extraCount > 0
                            ? '查看动态照片（另有 $extraCount 张）'
                            : '查看动态照片',
                        child: SpringPressable(
                          onTap: widget.onOpenPhoto == null
                              ? null
                              : () => _handleOpenPhotoThumbnail(pid),
                          borderRadius: 10,
                          child: Stack(
                            children: <Widget>[
                              _buildPhotoMiniTile(
                                context,
                                pid,
                                size: tileSize,
                              ),
                              if (extraCount > 0)
                                Positioned.fill(
                                  child: Container(
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(
                                        alpha: 0.48,
                                      ),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(
                                      '+$extraCount',
                                      style: ThemeTypography.monoMetaStyle(
                                        color: Colors.white,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSharedTrashBody(
    AppWindowSpec spec, {
    required bool isWide,
    required int nowMs,
    required List<SharedTrashEntry> entries,
  }) {
    if (entries.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: GalleryEmptyState(
            theme: widget.theme,
            illustration: GalleryEmptyIllustration.vaultShield,
            title: '30 天共同回收站为空',
            subtitle: '双方移除的共管照片都会在此温和暂存 30 天，标明移入人并可随时一键救回',
            privacyBadgeLabel: widget.store.isPaired
                ? '双人端到端加密 · 仅你们可见'
                : '仅存本机 · 未配对',
          ),
        ),
      );
    }

    final double hPad = isWidePadding(spec);
    return LayoutBuilder(
      builder: (context, constraints) {
        final double listAvailW = math.max(
          160.0,
          constraints.maxWidth - hPad * 2,
        );
        final int cols = isWide && listAvailW >= 620 ? 2 : 1;
        final double cardInnerW = cols == 2
            ? math.max(120.0, (listAvailW - 12.0) / 2.0 - 28.0)
            : math.max(120.0, listAvailW - 28.0);
        final int rowCount = cols == 1
            ? entries.length
            : (entries.length + 1) ~/ 2;
        return CustomScrollView(
          key: const Key('shared_trash_list'),
          slivers: <Widget>[
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 28),
              sliver: SliverList.separated(
                itemCount: rowCount,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (context, rowIndex) {
                  if (cols == 1) {
                    return _buildTrashEntryCard(
                      entries[rowIndex],
                      nowMs: nowMs,
                      cardInnerWidth: cardInnerW,
                    );
                  }
                  final int firstIdx = rowIndex * 2;
                  final int secondIdx = firstIdx + 1;
                  return IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Expanded(
                          child: _buildTrashEntryCard(
                            entries[firstIdx],
                            nowMs: nowMs,
                            stretchHeight: true,
                            cardInnerWidth: cardInnerW,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: secondIdx < entries.length
                              ? _buildTrashEntryCard(
                                  entries[secondIdx],
                                  nowMs: nowMs,
                                  stretchHeight: true,
                                  cardInnerWidth: cardInnerW,
                                )
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTrashEntryCard(
    SharedTrashEntry entry, {
    required int nowMs,
    bool stretchHeight = false,
    double cardInnerWidth = 320.0,
  }) {
    final String canonicalPhotoId = widget.store.mergeEngine
        .resolveCanonicalPhotoId(entry.photoId);
    final photo =
        widget.store.mergeEngine.photos[canonicalPhotoId] ??
        widget.store.mergeEngine.photos[entry.photoId];
    final actor = _memberDisplayName(entry.deletedByMemberId);
    final remainDays = entry.remainingDaysAt(nowMs);
    final bool isBusy = _busyPhotoIds.contains(entry.photoId);

    return OpticalSurfaceCard(
      key: Key('shared_trash_item_${entry.photoId}'),
      theme: widget.theme,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Semantics(
                button: true,
                label: '回收站照片预览',
                child: SpringPressable(
                  onTap: () => _handleOpenPhotoThumbnail(
                    entry.photoId,
                    isTrashSection: true,
                  ),
                  borderRadius: 10,
                  child: _buildPhotoMiniTile(context, entry.photoId, size: 64),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      photo?.caption.trim().isNotEmpty == true
                          ? photo!.caption
                          : '照片 ${entry.photoId}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 14.5,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '由 $actor 移入回收站',
                      key: Key('trash_actor_${entry.photoId}'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: <Widget>[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: widget.theme.surfaceSecondary,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '剩余 $remainDays 天',
                            style: ThemeTypography.monoMetaStyle(
                              color: widget.theme.textPrimary,
                              fontSize: 10.8,
                            ),
                          ),
                        ),
                        if (entry.wasMutualFavorite)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: widget.theme.warmGoldInk.withValues(
                                alpha: 0.14,
                              ),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '原双人挚爱',
                              style: ThemeTypography.editorialCaptionStyle(
                                color: widget.theme.warmGoldInk,
                                fontSize: 10.8,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (entry.reason.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              '移入备注：${entry.reason}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.editorialCaptionStyle(
                color: widget.theme.textSecondary,
                fontSize: 11.6,
              ),
            ),
          ],
          if (stretchHeight) const Spacer(),
          const SizedBox(height: 12),
          Builder(
            builder: (context) {
              final double textScale = MediaQuery.textScalerOf(
                context,
              ).scale(1.0);
              final bool stackActions =
                  cardInnerWidth < 276.0 || textScale >= 1.35;
              final Widget restoreOnlyBtn = clampResponsiveTextScale(
                context: context,
                maxScale: 1.2,
                child: Semantics(
                  button: true,
                  enabled: !isBusy,
                  label: '仅还原这张照片',
                  child: SpringPressable(
                    key: Key('trash_restore_only_${entry.photoId}'),
                    onTap: isBusy
                        ? null
                        : () => _restorePhoto(entry, enableFavoriteLock: false),
                    borderRadius: 12,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 9,
                      ),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: widget.theme.surfaceSecondary.withValues(
                          alpha: isBusy ? 0.35 : 0.65,
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        isBusy ? '处理中…' : '仅还原',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: widget.theme.textPrimary,
                          fontSize: 12.2,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ),
              );
              final Widget rescueLockBtn = clampResponsiveTextScale(
                context: context,
                maxScale: 1.2,
                child: Semantics(
                  button: true,
                  enabled: !isBusy,
                  label: '一键救回并设挚爱保护锁',
                  child: SpringPressable(
                    key: Key('trash_rescue_lock_${entry.photoId}'),
                    onTap: isBusy
                        ? null
                        : () => _restorePhoto(entry, enableFavoriteLock: true),
                    borderRadius: 12,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: widget.theme.controlActiveBg.withValues(
                          alpha: isBusy ? 0.55 : 1.0,
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          Icon(
                            Icons.shield_outlined,
                            size: 14,
                            color: widget.theme.controlActiveFg,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              isBusy ? '救回中…' : '救回并设保护锁',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.editorialCaptionStyle(
                                color: widget.theme.controlActiveFg,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
              if (stackActions) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    rescueLockBtn,
                    const SizedBox(height: 8),
                    restoreOnlyBtn,
                  ],
                );
              }
              return Row(
                children: <Widget>[
                  Expanded(child: restoreOnlyBtn),
                  const SizedBox(width: 8),
                  Expanded(flex: 2, child: rescueLockBtn),
                ],
              );
            },
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: Semantics(
              button: true,
              enabled: !isBusy,
              label: '从本机回收站彻底删除这张照片',
              child: SpringPressable(
                key: Key('trash_permanent_delete_${entry.photoId}'),
                onTap: isBusy
                    ? null
                    : () => _confirmPermanentlyDeletePhoto(entry),
                borderRadius: 999,
                child: Container(
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 10,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.delete_forever_outlined,
                        size: 15,
                        color: widget.theme.dangerColor.withValues(
                          alpha: isBusy ? 0.45 : 1.0,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          '彻底删除',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.theme.dangerColor.withValues(
                              alpha: isBusy ? 0.45 : 1.0,
                            ),
                            fontSize: 11.8,
                            fontWeight: FontWeight.w600,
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
    );
  }

  Widget _buildHiddenForMeBody(
    AppWindowSpec spec, {
    required bool isWide,
    required List<SyncPhotoRecord> photos,
  }) {
    final double hPad = isWidePadding(spec);
    return LayoutBuilder(
      builder: (context, constraints) {
        final double listAvailW = math.max(
          160.0,
          constraints.maxWidth - hPad * 2,
        );
        final int cols = isWide && listAvailW >= 620 ? 2 : 1;
        final double cardInnerW = cols == 2
            ? math.max(120.0, (listAvailW - 12.0) / 2.0 - 26.0)
            : math.max(120.0, listAvailW - 26.0);
        final int rowCount = cols == 1
            ? photos.length
            : (photos.length + 1) ~/ 2;

        return CustomScrollView(
          key: const Key('hidden_for_me_list'),
          slivers: <Widget>[
            SliverPadding(
              padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 14),
              sliver: SliverToBoxAdapter(
                child: OpticalSurfaceCard(
                  theme: widget.theme,
                  color: widget.theme.surfaceSecondary.withValues(alpha: 0.55),
                  suppressShadow: true,
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        Icons.visibility_off_outlined,
                        size: 18,
                        color: widget.theme.accent,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '「仅在我这里隐藏」是温柔的分歧出口：对方相册中 100% 完整保留且毫无感知，你随时可以在此取消隐藏。',
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.theme.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (photos.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 28),
                    child: GalleryEmptyState(
                      theme: widget.theme,
                      illustration: GalleryEmptyIllustration.albumFrame,
                      title: '暂无「仅在我这里隐藏」的照片',
                      subtitle: '遇到伴侣很喜欢但自己暂时不想看到的照片时，可选择仅在自己视角隐藏',
                      privacyBadgeLabel: widget.store.isPaired
                          ? '仅在本机隐藏 · 伴侣视图不受影响'
                          : '仅存本机安全区',
                    ),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 28),
                sliver: SliverList.separated(
                  itemCount: rowCount,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, rowIndex) {
                    if (cols == 1) {
                      return _buildHiddenPhotoCard(
                        photos[rowIndex],
                        cardInnerWidth: cardInnerW,
                      );
                    }
                    final int firstIdx = rowIndex * 2;
                    final int secondIdx = firstIdx + 1;
                    return IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Expanded(
                            child: _buildHiddenPhotoCard(
                              photos[firstIdx],
                              cardInnerWidth: cardInnerW,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: secondIdx < photos.length
                                ? _buildHiddenPhotoCard(
                                    photos[secondIdx],
                                    cardInnerWidth: cardInnerW,
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildHiddenPhotoCard(
    SyncPhotoRecord photo, {
    double cardInnerWidth = 320.0,
  }) {
    final bool isBusy = _busyPhotoIds.contains(photo.photoId);
    final Widget unhideBtn = clampResponsiveTextScale(
      context: context,
      maxScale: 1.2,
      child: Semantics(
        button: true,
        enabled: !isBusy,
        label: '取消隐藏照片',
        child: SpringPressable(
          key: Key('unhide_photo_btn_${photo.photoId}'),
          onTap: isBusy ? null : () => _unhidePhoto(photo),
          borderRadius: 999,
          child: Container(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: widget.theme.controlActiveBg.withValues(
                alpha: isBusy ? 0.55 : 1.0,
              ),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              isBusy ? '恢复中…' : '取消隐藏',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.editorialCaptionStyle(
                color: widget.theme.controlActiveFg,
                fontSize: 11.8,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );

    return OpticalSurfaceCard(
      key: Key('hidden_photo_card_${photo.photoId}'),
      theme: widget.theme,
      padding: const EdgeInsets.all(13),
      child: Builder(
        builder: (context) {
          final double textScale = MediaQuery.textScalerOf(context).scale(1.0);
          final bool stackUnhide =
              cardInnerWidth < 300.0 || textScale >= 1.35;
          final Widget infoRow = Row(
            children: <Widget>[
              Semantics(
                button: true,
                label: '已隐藏照片预览',
                child: SpringPressable(
                  onTap: () => _handleOpenPhotoThumbnail(
                    photo.photoId,
                    isHiddenSection: true,
                  ),
                  borderRadius: 10,
                  child: _buildPhotoMiniTile(context, photo.photoId, size: 58),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      photo.caption.trim().isNotEmpty
                          ? photo.caption
                          : '照片 ${photo.photoId}',
                      maxLines: stackUnhide ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 14.2,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      photo.dateLabel.isNotEmpty
                          ? '${photo.dateLabel} · 伴侣端正常可见'
                          : '伴侣端 100% 正常可见',
                      maxLines: stackUnhide ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 11.6,
                      ),
                    ),
                  ],
                ),
              ),
              if (!stackUnhide) ...<Widget>[
                const SizedBox(width: 8),
                Flexible(flex: 0, child: unhideBtn),
              ],
            ],
          );

          if (!stackUnhide) return infoRow;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              infoRow,
              const SizedBox(height: 8),
              Align(alignment: Alignment.centerRight, child: unhideBtn),
            ],
          );
        },
      ),
    );
  }

  Widget _buildPhotoMiniTile(
    BuildContext context,
    String photoId, {
    required double size,
  }) {
    if (widget.photoThumbnailBuilder != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: size,
          height: size,
          child: widget.photoThumbnailBuilder!(context, photoId),
        ),
      );
    }
    final String canonicalPhotoId = widget.store.mergeEngine
        .resolveCanonicalPhotoId(photoId);
    final photo =
        widget.store.mergeEngine.photos[canonicalPhotoId] ??
        widget.store.mergeEngine.photos[photoId];
    final hash = photoId.codeUnits.fold<int>(0, (acc, c) => acc + c);
    const tones = <Color>[
      Color(0xFFD9CFC5),
      Color(0xFFC9D4DC),
      Color(0xFFCCD6CE),
      Color(0xFFDDD1CC),
    ];
    final bg = tones[hash % tones.length];
    return Container(
      width: size,
      height: size,
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: widget.theme.isLight ? bg : widget.theme.surfaceSecondary,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: widget.theme.cardBorderColor, width: 0.6),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Icon(
              Icons.photo_outlined,
              size: 18,
              color: widget.theme.textSecondary,
            ),
            const SizedBox(height: 2),
            Text(
              photo?.dateLabel.isNotEmpty == true
                  ? photo!.dateLabel
                  : photoId.substring(
                      0,
                      photoId.length > 6 ? 6 : photoId.length,
                    ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.monoMetaStyle(
                color: widget.theme.textSecondary,
                fontSize: 9.2,
              ),
            ),
          ],
        ),
      ),
    );
  }

  double isWidePadding(AppWindowSpec spec) =>
      widget.embedded ? 0.0 : (spec.useLeftNavRail ? 4.0 : spec.horizontalPadding);

  int _countForSection(
    CoupleSafetyNetSection sec, {
    required List<CoupleActivityEvent> allEvents,
    required List<SharedTrashEntry> trashEntries,
    required List<SyncPhotoRecord> hiddenPhotos,
  }) => switch (sec) {
    CoupleSafetyNetSection.activityFeed => allEvents.length,
    CoupleSafetyNetSection.sharedTrash => trashEntries.length,
    CoupleSafetyNetSection.hiddenForMe => hiddenPhotos.length,
  };

  String _shortSectionLabel(CoupleSafetyNetSection sec) => switch (sec) {
    CoupleSafetyNetSection.activityFeed => '同框动态',
    CoupleSafetyNetSection.sharedTrash => '回收站',
    CoupleSafetyNetSection.hiddenForMe => '仅我隐藏',
  };

  IconData _iconForSection(CoupleSafetyNetSection sec) => switch (sec) {
    CoupleSafetyNetSection.activityFeed => Icons.inbox_outlined,
    CoupleSafetyNetSection.sharedTrash => Icons.restore_from_trash_rounded,
    CoupleSafetyNetSection.hiddenForMe => Icons.visibility_off_outlined,
  };
}
