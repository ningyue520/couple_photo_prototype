import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import 'viewer_delivery_postmark_card.dart';
import '../../models/time_capsule_model.dart';
import '../../services/album_library_store.dart';
import '../../services/guest_showcase_lock_controller.dart';
import '../../utils/photo_edit_actions.dart';
import '../../services/media_import_service.dart';
import '../../services/memory_interaction_store.dart';
import '../../services/rituals_store.dart';
import '../../services/sync/couple_space_store.dart';
import '../../theme/app_theme.dart';
import '../../widgets/album_action_sheets.dart';
import '../../widgets/gallery_page_route.dart';
import '../../widgets/glass_toast.dart';
import '../../widgets/liquid_pullout_menu.dart';
import '../../widgets/postcard_export_sheet.dart';
import '../../widgets/private_photo_share_choice.dart';
import '../../widgets/widget_studio_sheet.dart';
import '../love_bucket_list_page.dart';
import '../photo_compare_page.dart';
import '../time_frame_camera_page.dart';

/// 看图页「更多（···）」液态轻菜单构造器（V12.0 U-05 + A-02 模块拆解）。
///
/// - 顶排 4 枚高频大图标直达位：分享 / 明信片 / 同框对比 / 投递桌面；
/// - 中段分级保留全部原有清单动作，最底行双列收纳暗室与删除动作（全热区 >= 44×44dp）。
Future<void> showViewerMoreActionsMenu({
  required BuildContext context,
  required AdaptivePhotoTheme theme,
  required GlobalKey anchorKey,
  required LibraryPhotoEntry entry,
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  RitualsStore? ritualsStore,
  CoupleSpaceStore? coupleSpaceStore,
  required bool wideSpreadSnapshot,
  required bool showTabletClockEntry,
  required bool pinNoteModeActive,
  required bool coViewingEnabled,
  required bool canToggleCoView,
  required LiquidGlassBackdropMetrics initialPhotoBackdrop,
  LiquidGlassBackdropMetrics? wideCanvasBackdrop,
  required VoidCallback onStopMediaAndVoice,
  required VoidCallback onPrepareGuestShowcase,
  required VoidCallback onTogglePinNoteMode,
  required VoidCallback onToggleCoViewing,
  required VoidCallback onOpenExifDarkroom,
  required VoidCallback onOpenClockAlbum,
  required Future<void> Function(BuildContext ctx, LibraryPhotoEntry target)?
      onRequestEditPhoto,
  required Future<void> Function(BuildContext ctx, LibraryPhotoEntry target)?
      onRequestMovePhoto,
  required VoidCallback onReconcileAfterMove,
  required Future<void> Function() onMoveToVault,
  required Future<void> Function() onSoftDelete,
}) async {
  final int pinCount = coupleSpaceStore != null
      ? coupleSpaceStore.mergeEngine.pinNotesForPhoto(entry.photo.id).length
      : 0;

  void shareSinglePhoto() {
    if (!context.mounted) return;
    onStopMediaAndVoice();
    final String rawPath = entry.photo.assetPath.trim();
    if (rawPath.isEmpty ||
        rawPath.startsWith('sync://') ||
        rawPath.startsWith('assets/') ||
        rawPath.startsWith('asset:')) {
      GlassToast.show(
        context,
        '当前照片未保存在本机公共文件，可使用「明信片」导出分享',
        theme: theme,
        icon: Icons.ios_share_rounded,
      );
      return;
    }
    unawaited(() async {
      final snapshot = PhotoShareSnapshot(entry, libraryStore, coupleSpaceStore);
      final privacy = await choosePrivatePhotoShare(
        context,
        filePaths: <String>[rawPath],
        motionCount: entry.photo.isLivePhoto ? 1 : 0,
        canPublish: () => context.mounted && snapshot.stillAllowed,
      );
      if (!context.mounted || privacy == null) return;
      if (!snapshot.stillAllowed) {
        GlassToast.show(context, '照片状态已变化，请重新选择', theme: theme);
        return;
      }
      final res = await MediaImportService.instance.shareFile(
        rawPath,
        privacy: privacy,
        canPublish: () => context.mounted && snapshot.stillAllowed,
      );
      if (!context.mounted || res.ok) return;
      GlassToast.show(
        context,
        privacy ? '隐私分享失败，请确认照片仍可访问且为支持的 JPEG 或 PNG' : '拉起系统分享失败，可使用「明信片」导出保存或分享',
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    }());
  }

  void openPostcard() {
    if (!context.mounted) return;
    onStopMediaAndVoice();
    showPostcardExportSheet(
      context,
      entry: entry,
      libraryStore: libraryStore,
      interactionStore: interactionStore,
      coupleSpaceStore: coupleSpaceStore,
      theme: theme,
    );
  }

  Future<void> deliverToWidget() => sendWidgetDelivery(context, entry, libraryStore,
      coupleSpaceStore, ritualsStore, theme);

  void openEditMeta() {
    if (!context.mounted) return;
    unawaited(() async {
      if (onRequestEditPhoto != null) {
        await onRequestEditPhoto(context, entry);
      } else {
        await showEditPhotoMetaDialog(
          context,
          libraryStore: libraryStore,
          entry: entry,
          theme: theme,
        );
      }
    }());
  }

  void openCompare() {
    if (!context.mounted) return;
    onStopMediaAndVoice();
    final List<PhotoItem> albumPhotos = entry.album.photos;
    PhotoItem? partnerPhoto;
    final int currentIdx = albumPhotos.indexWhere((p) => p.id == entry.photo.id);
    if (albumPhotos.length >= 2) {
      if (currentIdx >= 0 && currentIdx + 1 < albumPhotos.length) {
        partnerPhoto = albumPhotos[currentIdx + 1];
      } else if (currentIdx > 0) {
        partnerPhoto = albumPhotos[currentIdx - 1];
      } else {
        partnerPhoto = albumPhotos.firstWhere(
          (p) => p.id != entry.photo.id,
          orElse: () => entry.photo,
        );
      }
    } else {
      final allEntries = libraryStore.allPhotoEntries();
      for (final other in allEntries) {
        if (other.photo.id != entry.photo.id) {
          partnerPhoto = other.photo;
          break;
        }
      }
    }
    if (partnerPhoto == null || partnerPhoto.id == entry.photo.id) {
      GlassToast.show(
        context,
        '再多收藏一张照片即可开启并排与卷帘对比',
        theme: theme,
        icon: Icons.compare_rounded,
      );
      return;
    }
    unawaited(
      Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          builder: (_) => PhotoComparePage(
            photoA: entry.photo,
            photoB: partnerPhoto!,
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            albumId: entry.album.albumId,
          ),
        ),
      ),
    );
  }

  void openWidgetStudio() {
    if (!context.mounted) return;
    onStopMediaAndVoice();
    unawaited(() async {
      final RitualsStore? externalStore = ritualsStore;
      final RitualsStore store = externalStore ?? RitualsStore();
      try {
        if (externalStore == null) {
          await store.load().catchError((Object _) {});
          if (!context.mounted) return;
        }
        await showWidgetStudioSheet(
          context,
          couple: coupleSpaceStore, interactions: interactionStore,
          theme: theme,
          libraryStore: libraryStore,
          ritualsStore: store,
        );
      } finally {
        if (externalStore == null) {
          try {
            await store.flushChanges();
          } catch (_) {}
          store.dispose();
        }
      }
    }());
  }

  final List<LiquidPulloutMenuAction> topQuickActions =
      <LiquidPulloutMenuAction>[
        LiquidPulloutMenuAction(
          key: const Key('viewer_quick_share_btn'),
          icon: Icons.ios_share_rounded,
          label: '分享',
          semanticLabel: '快速系统分享照片',
          onTap: shareSinglePhoto,
        ),
        LiquidPulloutMenuAction(
          key: const Key('viewer_quick_postcard_btn'),
          icon: Icons.auto_awesome_mosaic_outlined,
          label: '明信片',
          semanticLabel: '快速制作明信片',
          onTap: openPostcard,
        ),
        LiquidPulloutMenuAction(
          key: const Key('viewer_quick_compare_btn'),
          icon: Icons.compare_rounded,
          label: '同框对比',
          semanticLabel: '快速进入同框对比',
          onTap: openCompare,
        ),
        LiquidPulloutMenuAction(
          key: const Key('viewer_quick_widget_btn'),
          icon: Icons.widgets_outlined,
          label: '投递桌面',
          semanticLabel: '快速投递桌面杂志小组件',
          onTap: openWidgetStudio,
        ),
      ];

  final List<LiquidPulloutMenuAction> actions = <LiquidPulloutMenuAction>[
    if (coupleSpaceStore?.isPaired == true &&
        !TimeCapsuleEntry.isForbiddenVaultPath(entry.photo.assetPath) &&
        coupleSpaceStore!.isPhotoDeliverableToPartner(
          photoId: entry.photo.id,
          albumId: entry.album.albumId,
        ))
      LiquidPulloutMenuAction(
        key: const Key('viewer_deliver_to_widget'),
        icon: Icons.widgets_outlined,
        label: '投递到 TA 桌面',
        isPrimary: true,
        onTap: () => unawaited(deliverToWidget()),
      ),
    LiquidPulloutMenuAction(
      icon: Icons.auto_awesome_mosaic_outlined,
      label: '生成明信片分享',
      isPrimary: true,
      inlineActions: [
        LiquidPulloutMenuAction(
          key: const Key('viewer_guest_showcase_tile'),
          icon: Icons.lock_outline_rounded,
          label: '借人看图锁定',
          onTap: () {
            if (!context.mounted) return;
            onPrepareGuestShowcase();
            unawaited(GuestShowcaseLockController.instance.begin(
              context,
              library: libraryStore,
              couple: coupleSpaceStore,
              albumId: entry.album.albumId,
              initialId: entry.photo.id,
            ));
          },
        ),
      ],
      onTap: openPostcard,
    ),
    LiquidPulloutMenuAction(
      icon: Icons.edit_note_rounded,
      label: '编辑心情短句与地点',
      isPrimary: true,
      onTap: openEditMeta,
      inlineActions: [
        for (final tags in [false, true])
          LiquidPulloutMenuAction(
            key: Key(tags ? 'viewer_edit_tags' : 'viewer_edit_date_city'),
            icon: tags ? Icons.sell_outlined : Icons.event_outlined,
            label: tags ? '标签' : '拍摄日期与城市',
            onTap: () => unawaited(editPhotoSelection(context, theme, libraryStore, [entry.photo], tags: tags)),
          ),
      ],
    ),
    if (coupleSpaceStore != null)
      LiquidPulloutMenuAction(
        key: const Key('viewer_pin_note_tile'),
        icon: pinNoteModeActive
            ? Icons.push_pin_rounded
            : Icons.push_pin_outlined,
        label: pinNoteModeActive ? '退出贴批注' : '贴角落批注',
        isPrimary: true,
        accentTint: pinNoteModeActive,
        trailingBadge: pinCount > 0 ? '$pinCount 条' : null,
        onTap: onTogglePinNoteMode,
      ),
    LiquidPulloutMenuAction(
      key: const Key('viewer_time_frame_tile'),
      icon: Icons.camera_enhance_outlined,
      label: '以此图跨时空同框',
      isPrimary: true,
      onTap: () {
        if (!context.mounted) return;
        unawaited(() async {
          onStopMediaAndVoice();
          await openTimeFrameCameraPage(
            context,
            theme: theme,
            libraryStore: libraryStore,
            initialReferencePhoto: entry.photo,
            initialTargetAlbumId: entry.album.albumId,
          );
        }());
      },
    ),
    LiquidPulloutMenuAction(
      key: const Key('viewer_light_bucket_tile'),
      icon: Icons.checklist_rounded,
      label: '点亮恋爱小事',
      isPrimary: true,
      onTap: () {
        if (!context.mounted) return;
        unawaited(() async {
          onStopMediaAndVoice();
          final RitualsStore? externalStore = ritualsStore;
          final RitualsStore store = externalStore ?? RitualsStore();
          try {
            if (externalStore == null) {
              await store.load().catchError((Object _) {});
              if (!context.mounted) return;
            }
            await showBucketQuickLightSheet(
              context,
              theme: theme,
              libraryStore: libraryStore,
              ritualsStore: store,
              entry: entry,
              coupleSpaceStore: coupleSpaceStore,
            );
          } finally {
            if (externalStore == null) {
              try {
                await store.flushChanges();
              } catch (_) {}
              store.dispose();
            }
          }
        }());
      },
    ),
    if (canToggleCoView)
      LiquidPulloutMenuAction(
        key: const Key('viewer_coview_toggle_tile'),
        icon: coViewingEnabled
            ? Icons.stop_screen_share_outlined
            : Icons.group_outlined,
        label: coViewingEnabled ? '退出双人同屏一起看' : '开启双人同屏一起看',
        accentTint: coViewingEnabled,
        onTap: onToggleCoViewing,
      ),
    LiquidPulloutMenuAction(
      key: const Key('viewer_exif_darkroom_tile'),
      icon: Icons.tune_rounded,
      label: '照片暗房参数与主色调',
      onTap: onOpenExifDarkroom,
    ),
    if (showTabletClockEntry)
      LiquidPulloutMenuAction(
        key: const Key('viewer_clock_album_tile'),
        icon: Icons.schedule_rounded,
        label: '以此图开启桌面时钟',
        onTap: onOpenClockAlbum,
      ),
    LiquidPulloutMenuAction(
      icon: Icons.photo_album_outlined,
      label: '设为「${entry.album.title}」封面',
      onTap: () {
        if (!context.mounted) return;
        libraryStore.setAlbumCover(
          albumId: entry.album.albumId,
          photoId: entry.photo.id,
        );
        V3HapticsBridge.trigger('glass_switch');
        GlassToast.show(
          context,
          '已设为「${entry.album.title}」封面',
          theme: theme,
          icon: Icons.check_circle_outline_rounded,
        );
      },
    ),
    if (onRequestMovePhoto != null)
      LiquidPulloutMenuAction(
        icon: Icons.drive_file_move_outlined,
        label: '移动到其他相册',
        onTap: () {
          if (!context.mounted) return;
          unawaited(() async {
            onStopMediaAndVoice();
            await onRequestMovePhoto(context, entry);
            if (!context.mounted) return;
            onReconcileAfterMove();
          }());
        },
      ),
  ];

  final List<LiquidPulloutMenuAction> bottomSplitActions =
      <LiquidPulloutMenuAction>[
        LiquidPulloutMenuAction(
          key: const Key('viewer_move_to_vault_tile'),
          icon: Icons.lock_outline_rounded,
          label: '移入隐私暗室',
          onTap: () {
            if (!context.mounted) return;
            unawaited(onMoveToVault());
          },
        ),
        LiquidPulloutMenuAction(
          icon: Icons.delete_outline_rounded,
          label: '删除这张照片',
          isDestructive: true,
          onTap: () {
            if (!context.mounted) return;
            unawaited(onSoftDelete());
          },
        ),
      ];

  await showLiquidPulloutMenu<void>(
    context: context,
    theme: theme,
    anchorKey: anchorKey,
    topQuickActions: topQuickActions,
    actions: actions,
    bottomSplitActions: bottomSplitActions,
    maxPrimaryActions: 5,
    enableBlur: true,
    backdropMetrics: initialPhotoBackdrop,
    backdropImagePath: entry.photo.assetPath,
    backdropSampleRegion: wideSpreadSnapshot
        ? const Rect.fromLTWH(0.55, 0.06, 0.45, 0.62)
        : const Rect.fromLTWH(0.32, 0.08, 0.66, 0.58),
    canvasBlendBackdrop: wideCanvasBackdrop,
    canvasBlendWeight: wideSpreadSnapshot ? 0.45 : 0.0,
  );
}
