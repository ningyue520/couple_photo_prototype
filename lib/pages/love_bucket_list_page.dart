import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../data/love_bucket_list_catalog.dart';
import '../models/bucket_list_model.dart';
import '../models/vision_cluster_model.dart';
import '../services/album_library_store.dart';
import '../services/haptics_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/offline_vision_service.dart';
import '../services/rituals_store.dart';
import '../services/sound_service.dart';
import '../services/vault_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/bucket_photo_picker_sheet.dart';
import '../widgets/bucket_poster_export_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/spring_pressable.dart';
import 'photo_viewer_page.dart';
import 'time_frame_camera_page.dart';

/// 打开《恋爱百事志》照片点亮成就墙独立二级页（三卷体系 + 每日限 1 件 + 见证票根）。
Future<void> openLoveBucketListPage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  required RitualsStore ritualsStore,
  OfflineVisionService? visionService,
}) {
  V3HapticsBridge.trigger('light_tap');
  return Navigator.of(context).push<void>(
    GalleryPageRoute<void>(
      builder: (_) => LoveBucketListPage(
        theme: theme,
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        ritualsStore: ritualsStore,
        visionService: visionService,
      ),
    ),
  );
}

/// 供看图页「更多 -> 点亮恋爱小事」使用的快捷点亮面板（同步执行每日限 1 件与一图限绑 1 件校验）。
Future<void> showBucketQuickLightSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required RitualsStore ritualsStore,
  required LibraryPhotoEntry entry,
}) async {
  V3HapticsBridge.trigger('light_tap');
  if (!ritualsStore.isLoaded) {
    await ritualsStore.load().catchError((Object _) {});
    if (!context.mounted) return;
  }
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: const Color(0x661C1917),
    builder: (sheetCtx) => _BucketQuickLightSheetBody(
      hostContext: context,
      theme: theme,
      libraryStore: libraryStore,
      ritualsStore: ritualsStore,
      entry: entry,
    ),
  );
}

enum _BucketStatusFilter { all, completed, pending }

enum _BucketPhotoVisualState {
  none,
  publicPhoto,
  deletedDegraded,
  vaultSealed,
}

String _formatCountdownHhMm(Duration duration) {
  final totalMinutes = math.max(1, (duration.inSeconds / 60).ceil());
  final hours = (totalMinutes ~/ 60).toString().padLeft(2, '0');
  final mins = (totalMinutes % 60).toString().padLeft(2, '0');
  return '$hours:$mins';
}

class LoveBucketListPage extends StatefulWidget {
  const LoveBucketListPage({
    super.key,
    required this.theme,
    required this.libraryStore,
    required this.interactionStore,
    required this.ritualsStore,
    this.visionService,
    this.clock,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final RitualsStore ritualsStore;
  final OfflineVisionService? visionService;

  /// 可选时钟注入（便于测试校验自然日与倒计时）。
  final DateTime Function()? clock;

  @override
  State<LoveBucketListPage> createState() => _LoveBucketListPageState();
}

class _LoveBucketListPageState extends State<LoveBucketListPage> {
  BucketVolume _selectedVolume = BucketVolume.volume1;
  BucketChapter? _selectedChapter;
  _BucketStatusFilter _statusFilter = _BucketStatusFilter.all;
  bool _showHiddenItems = false;
  final math.Random _random = math.Random();

  OfflineVisionService get _vision =>
      widget.visionService ?? OfflineVisionService.instance;

  DateTime get _now => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    if (!widget.ritualsStore.isLoaded) {
      unawaited(widget.ritualsStore.load().catchError((Object _) {}));
    }
  }

  static bool _isVaultLikePath(String? path) {
    if (path == null) return false;
    final lower = path.trim().replaceAll('\\', '/').toLowerCase();
    return lower.contains('/private_vault/') ||
        lower.contains('/vault_media/') ||
        lower.contains('/vault_thumbs/') ||
        lower.endsWith('.wyv');
  }

  static bool _isVaultLikeAlbumId(String? albumId) {
    if (albumId == null) return false;
    final lower = albumId.trim().toLowerCase();
    return lower == '__vault__' ||
        lower.startsWith('vault_') ||
        lower.contains('private_vault');
  }

  ({
    _BucketPhotoVisualState state,
    LibraryPhotoEntry? entry,
  }) _resolvePhotoState(
    BucketCompletionRecord rec,
    Map<String, LibraryPhotoEntry> publicById,
    VaultStore? vaultStore,
  ) {
    final pid = rec.photoId?.trim();
    final isVaultRecord =
        _isVaultLikePath(rec.photoPathSnapshot) ||
        _isVaultLikeAlbumId(rec.albumId) ||
        (pid != null &&
            pid.isNotEmpty &&
            vaultStore != null &&
            vaultStore.items.any((v) => v.id == pid));
    if (isVaultRecord) {
      return (state: _BucketPhotoVisualState.vaultSealed, entry: null);
    }
    if (pid != null && pid.isNotEmpty) {
      final matched = publicById[pid];
      if (matched != null && !_isVaultLikePath(matched.photo.assetPath)) {
        return (state: _BucketPhotoVisualState.publicPhoto, entry: matched);
      }
      return (state: _BucketPhotoVisualState.deletedDegraded, entry: null);
    }
    if (rec.hasPhotoReference) {
      return (state: _BucketPhotoVisualState.deletedDegraded, entry: null);
    }
    return (state: _BucketPhotoVisualState.none, entry: null);
  }

  static String _formatCompletedDate(int ms) {
    if (ms <= 0 || ms > 4102444800000) return '已点亮';
    try {
      final dt = DateTime.fromMillisecondsSinceEpoch(ms);
      return '${dt.year}.${dt.month.toString().padLeft(2, '0')}.${dt.day.toString().padLeft(2, '0')}';
    } catch (_) {
      return '已点亮';
    }
  }

  bool _isWeeklyPromiseToday(BucketListState state, String itemId) {
    if (state.weeklyPromiseItemId != itemId) return false;
    final todayKey = RitualsStore.dayKeyOf(_now);
    return state.weeklyPromiseDayKey == todayKey;
  }

  Future<void> _showDailyLimitNoticeCard(BucketListItemDef targetItem) async {
    V3HapticsBridge.trigger('light_tap');
    final now = _now;
    final todayId = widget.ritualsStore.todayCompletedItemId(now);
    final todayItem = todayId == null
        ? null
        : LoveBucketCatalog.findItem(widget.ritualsStore.bucketList, todayId);
    final remaining = widget.ritualsStore.remainingDurationUntilTomorrow(now);
    final countdown = _formatCountdownHhMm(remaining);
    final theme = widget.theme;

    final action = await showDialog<String>(
      context: context,
      builder: (dCtx) {
        return AlertDialog(
          key: const Key('bucket_daily_limit_dialog'),
          backgroundColor: theme.paperFrameBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          title: Row(
            children: <Widget>[
              Icon(Icons.hourglass_bottom_rounded, size: 18, color: theme.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '今日的浪漫已满格',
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
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '今天已经点亮了《${todayItem?.title ?? '今日小事'}》，把下一份浪漫留给明天吧 · 距明日可打卡还剩 $countdown',
                style: AppTheme.bodyStyle.copyWith(
                  color: theme.textPrimary,
                  fontSize: 13.6,
                  height: 1.55,
                ),
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  color: theme.cardSurfaceBg,
                  border: Border.all(
                    color: theme.cardBorderColor,
                    width: theme.cardBorderWidth,
                  ),
                ),
                child: Row(
                  children: <Widget>[
                    Text(
                      targetItem.codeLabel,
                      style: ThemeTypography.metaStyle(
                        color: theme.accent,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        targetItem.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.bodyStyle(
                          color: theme.textPrimary,
                          fontSize: 12.8,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dCtx).pop('dismiss'),
              child: Text(
                '好，明天见',
                style: TextStyle(color: theme.textSecondary),
              ),
            ),
            TextButton(
              key: const Key('bucket_set_tomorrow_promise_btn'),
              onPressed: () => Navigator.of(dCtx).pop('promise'),
              child: Text(
                '设为明日约定',
                style: TextStyle(
                  color: theme.accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );

    if (!mounted || action != 'promise') return;
    await widget.ritualsStore.setTomorrowPromise(targetItem.id);
    if (!mounted) return;
    GlassToast.show(
      context,
      '已将《${targetItem.title}》设为明日约定',
      theme: widget.theme,
      icon: Icons.event_available_outlined,
    );
  }

  Future<void> _openLightUpFlow(
    BucketListItemDef item, {
    BucketCompletionRecord? existing,
    bool isLiveCaptured = false,
  }) async {
    final now = _now;
    // 新点亮时严格执行按本地自然日每日最多 1 件校验；修改当日或已有条目放行
    if (existing == null && !widget.ritualsStore.canCompleteToday(item.id, now)) {
      await _showDailyLimitNoticeCard(item);
      return;
    }

    final state = widget.ritualsStore.bucketList;
    final isWeeklyToday = _isWeeklyPromiseToday(state, item.id);
    final beforeVol1Done = widget.ritualsStore.isVolume1Completed;

    final selection = await showBucketPhotoPickerSheet(
      context,
      theme: widget.theme,
      libraryStore: widget.libraryStore,
      ritualsStore: widget.ritualsStore,
      item: item,
      initialNote: existing?.note ?? '',
      initialPhotoId: existing?.photoId,
      initialLocation: existing?.locationLabel,
      isWeeklyPromiseToday: isWeeklyToday,
      isLiveCaptured: isLiveCaptured,
      visionService: _vision,
    );
    if (!mounted || selection == null) return;

    if (selection.openTimeFrameCamera) {
      final beforeIds = widget.libraryStore
          .allPhotoEntries()
          .map((e) => e.photo.id)
          .toSet();
      final albumId = widget.libraryStore.albums.firstOrNull?.albumId;
      await openTimeFrameCameraPage(
        context,
        theme: widget.theme,
        libraryStore: widget.libraryStore,
        initialTargetAlbumId: albumId,
      );
      if (!mounted) return;
      LibraryPhotoEntry? newlyCaptured;
      for (final entry in widget.libraryStore.orderedPhotoEntries) {
        if (!beforeIds.contains(entry.photo.id)) {
          newlyCaptured = entry;
          break;
        }
      }
      if (newlyCaptured != null) {
        await _openLightUpFlow(
          item,
          existing: BucketCompletionRecord(
            itemId: item.id,
            completedAtMs: now.millisecondsSinceEpoch,
            photoId: newlyCaptured.photo.id,
            albumId: newlyCaptured.album.albumId,
            photoPathSnapshot: newlyCaptured.photo.assetPath,
            note: selection.note,
            locationLabel: newlyCaptured.photo.location,
          ),
          isLiveCaptured: true,
        );
      }
      return;
    }

    await widget.ritualsStore.completeBucketItem(
      itemId: item.id,
      photoId: selection.entry?.photo.id,
      albumId: selection.entry?.album.albumId,
      photoPathSnapshot: selection.entry?.photo.assetPath,
      note: selection.note,
      completedAtMs: existing?.completedAtMs,
      completedDayKey: existing?.effectiveDayKey ?? RitualsStore.dayKeyOf(now),
      isLiveOnSite: existing?.isLiveOnSite == true || selection.isLiveOnSite,
      locationLabel: selection.locationLabel,
      now: now,
    );
    if (!mounted) return;

    GlassToast.show(
      context,
      existing == null
          ? '已盖章点亮「${item.title}」'
          : '已更新「${item.title}」票根',
      theme: widget.theme,
      icon: Icons.auto_awesome_rounded,
    );

    if (!beforeVol1Done &&
        widget.ritualsStore.isVolume1Completed &&
        !widget.ritualsStore.isVolume2Unlocked) {
      await _showVolume2UnlockCeremonyDialog();
    }
  }

  Future<void> _showVolume2UnlockCeremonyDialog() async {
    if (!widget.ritualsStore.isVolume1Completed) return;
    final theme = widget.theme;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    unawaited(SoundService.instance.playSfx(AppSoundEffect.sparkle));

    final confirm = await showDialog<bool>(
      context: context,
      builder: (dCtx) {
        return AlertDialog(
          key: const Key('bucket_volume2_ceremony_dialog'),
          backgroundColor: theme.paperFrameBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(26),
            side: BorderSide(
              color: theme.accent.withValues(alpha: 0.48),
              width: 1.0,
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: reduceMotion ? 1.0 : 0.72, end: 1.0),
                duration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 520),
                curve: Curves.easeOutBack,
                builder: (_, scale, child) =>
                    Transform.scale(scale: scale, child: child),
                child: Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: theme.accent.withValues(
                      alpha: theme.isLight ? 0.14 : 0.24,
                    ),
                    border: Border.all(
                      color: theme.accent.withValues(alpha: 0.55),
                      width: 1.0,
                    ),
                  ),
                  child: Icon(
                    Icons.auto_awesome_rounded,
                    size: 30,
                    color: theme.accent,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '第一卷 100 / 100 圆满点亮',
                textAlign: TextAlign.center,
                style: ThemeTypography.metaStyle(
                  color: theme.accent,
                  fontSize: 11.8,
                  fontWeight: FontWeight.w600,
                ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
              ),
              const SizedBox(height: 6),
              Text(
                '启封第二卷《深海与共鸣》',
                textAlign: TextAlign.center,
                style: AppTheme.albumTitleStyle.copyWith(
                  fontSize: 20,
                  color: theme.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '你们已携手走过初见与烟火的全部 100 件小事。全新 5 大进阶篇章（NO.101–NO.200）火漆封印已松动，准备好一起探索更深处的共鸣了吗？',
                textAlign: TextAlign.center,
                style: AppTheme.bodyStyle.copyWith(
                  color: theme.textSecondary,
                  fontSize: 13.2,
                  height: 1.5,
                ),
              ),
            ],
          ),
          actionsAlignment: MainAxisAlignment.center,
          actions: <Widget>[
            SpringPressable(
              key: const Key('bucket_ceremony_confirm_unlock_btn'),
              onTap: () => Navigator.of(dCtx).pop(true),
              borderRadius: 999,
              rippleColor: theme.accent,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: theme.controlActiveBg,
                ),
                child: Text(
                  '破蜡启封第二卷',
                  style: ThemeTypography.bodyStyle(
                    color: theme.controlActiveFg,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );

    if (!mounted || confirm != true) return;
    final unlocked = await widget.ritualsStore.unlockVolume2();
    if (!mounted || !unlocked) return;
    setState(() {
      _selectedVolume = BucketVolume.volume2;
      _selectedChapter = null;
    });
    GlassToast.show(
      context,
      '第二卷《深海与共鸣》已正式启封！',
      theme: widget.theme,
      icon: Icons.auto_awesome_rounded,
    );
  }

  Future<void> _openCompletedDetailSheet(
    BucketListItemDef item,
    BucketCompletionRecord rec,
    _BucketPhotoVisualState photoState,
    LibraryPhotoEntry? entry,
  ) async {
    V3HapticsBridge.trigger('light_tap');
    final theme = widget.theme;
    final isTodayItem = widget.ritualsStore.todayCompletedItemId(_now) == item.id;

    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0x661C1917),
      builder: (sheetCtx) {
        final maxH = (MediaQuery.sizeOf(sheetCtx).height * 0.78).clamp(
          260.0,
          560.0,
        );
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxH),
              child: Container(
                key: const Key('bucket_item_detail_sheet'),
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
                decoration: BoxDecoration(
                  color: theme.paperFrameBg,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: theme.cardBorderColor,
                    width: theme.cardBorderWidth,
                  ),
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Text(
                              item.codeLabel,
                              style: ThemeTypography.metaStyle(
                                color: theme.accent,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ).copyWith(
                                fontFeatures: ThemeTypography.tabularFigures,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                item.title,
                                maxLines: 2,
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
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: <Widget>[
                            Text(
                              '点亮于 ${_formatCompletedDate(rec.completedAtMs)}',
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: 11.8,
                              ).copyWith(
                                fontFeatures: ThemeTypography.tabularFigures,
                              ),
                            ),
                            if (rec.locationLabel != null &&
                                rec.locationLabel!.isNotEmpty)
                              Text(
                                '· ${rec.locationLabel}',
                                style: ThemeTypography.metaStyle(
                                  color: theme.textSecondary,
                                  fontSize: 11.8,
                                ),
                              ),
                            if (rec.isLiveOnSite)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: const Color(0xFFD4A24C)
                                      .withValues(alpha: 0.18),
                                ),
                                child: Text(
                                  '现场打卡 ✨',
                                  style: ThemeTypography.metaStyle(
                                    color: theme.isLight
                                        ? const Color(0xFF946616)
                                        : const Color(0xFFF3CF88),
                                    fontSize: 10.4,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        if (rec.note.trim().isNotEmpty) ...<Widget>[
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              color: theme.cardSurfaceBg,
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: theme.cardBorderWidth,
                              ),
                            ),
                            child: Text(
                              rec.note.trim(),
                              style: AppTheme.bodyStyle.copyWith(
                                color: theme.textPrimary,
                                fontSize: 13.5,
                                height: 1.5,
                              ),
                            ),
                          ),
                        ],
                        if (photoState ==
                            _BucketPhotoVisualState.deletedDegraded) ...<Widget>[
                          const SizedBox(height: 10),
                          Text(
                            '原绑定照片已移除 · 已纪念，待补选照片',
                            style: ThemeTypography.metaStyle(
                              color: theme.accent,
                              fontSize: 12,
                            ),
                          ),
                        ] else if (photoState ==
                            _BucketPhotoVisualState.vaultSealed) ...<Widget>[
                          const SizedBox(height: 10),
                          Text(
                            '已点亮 · 暗室珍藏（出于隐私保护不直接展示缩略图）',
                            style: ThemeTypography.metaStyle(
                              color: theme.accent,
                              fontSize: 12,
                            ),
                          ),
                        ],
                        const SizedBox(height: 14),
                        if (photoState == _BucketPhotoVisualState.publicPhoto &&
                            entry != null)
                          ListTile(
                            key: const Key('bucket_detail_view_photo_btn'),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              Icons.photo_outlined,
                              color: theme.accent,
                            ),
                            title: Text(
                              '查看点亮照片',
                              style: TextStyle(color: theme.textPrimary),
                            ),
                            onTap: () => Navigator.of(sheetCtx).pop('view'),
                          ),
                        ListTile(
                          key: const Key('bucket_detail_change_photo_btn'),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.edit_outlined,
                            color: theme.accent,
                          ),
                          title: Text(
                            photoState ==
                                    _BucketPhotoVisualState.deletedDegraded
                                ? '补选照片与修改见证语'
                                : '更换照片或编辑见证语',
                            style: TextStyle(color: theme.textPrimary),
                          ),
                          onTap: () => Navigator.of(sheetCtx).pop('edit'),
                        ),
                        ListTile(
                          key: const Key('bucket_detail_uncomplete_btn'),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            Icons.restart_alt_rounded,
                            color: theme.dangerColor,
                          ),
                          title: Text(
                            isTodayItem ? '撤销今日点亮（释放今日名额）' : '取消点亮',
                            style: TextStyle(color: theme.dangerColor),
                          ),
                          onTap: () => Navigator.of(sheetCtx).pop('uncomplete'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );

    if (!mounted || action == null) return;
    if (action == 'view' && entry != null) {
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          builder: (_) => PhotoViewerPage(
            entries: <LibraryPhotoEntry>[entry],
            initialIndex: 0,
            interactionStore: widget.interactionStore,
            libraryStore: widget.libraryStore,
            thumbnailProviders: const <String, ImageProvider>{},
          ),
        ),
      );
    } else if (action == 'edit') {
      await _openLightUpFlow(item, existing: rec);
    } else if (action == 'uncomplete') {
      await widget.ritualsStore.uncompleteBucketItem(item.id);
      if (mounted) {
        GlassToast.show(
          context,
          isTodayItem
              ? '已撤销今日点亮，今日打卡名额已释放'
              : '已取消点亮「${item.title}」',
          theme: widget.theme,
          icon: Icons.info_outline_rounded,
        );
      }
    }
  }

  Future<void> _openInspirationDrawDialog() async {
    V3HapticsBridge.trigger('light_tap');
    final state = widget.ritualsStore.bucketList;
    final pending = LoveBucketCatalog.mergedItems(state)
        .where((item) => !state.isCompleted(item.id))
        .toList(growable: false);
    if (pending.isEmpty) {
      GlassToast.show(
        context,
        '当前卷别已全部点亮！可以前往第三卷续写专属小事',
        theme: widget.theme,
        icon: Icons.auto_awesome_rounded,
      );
      return;
    }

    var picked = pending[_random.nextInt(pending.length)];
    final result = await showDialog<({String action, BucketListItemDef item})>(
      context: context,
      builder: (dCtx) {
        final theme = widget.theme;
        return StatefulBuilder(
          builder: (dCtx, setDialogState) {
            return AlertDialog(
              key: const Key('bucket_inspiration_draw_dialog'),
              backgroundColor: theme.paperFrameBg,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(24),
                side: BorderSide(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              title: Row(
                children: <Widget>[
                  Icon(
                    Icons.auto_awesome_outlined,
                    size: 18,
                    color: theme.accent,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '今日灵感抽签',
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
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(6),
                      color: theme.accent.withValues(
                        alpha: theme.isLight ? 0.12 : 0.22,
                      ),
                    ),
                    child: Text(
                      '${picked.codeLabel} · ${picked.chapter.label}',
                      style: ThemeTypography.metaStyle(
                        color: theme.accent,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    picked.title,
                    style: AppTheme.albumTitleStyle.copyWith(
                      fontSize: 19,
                      color: theme.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    picked.subtitle,
                    style: AppTheme.bodyStyle.copyWith(
                      fontSize: 13.2,
                      height: 1.45,
                      color: theme.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '设为「本周约定」并在约定当天现拍点亮，可额外点亮「现场打卡 ✨」金色徽章',
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary.withValues(alpha: 0.8),
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
              actions: <Widget>[
                if (pending.length > 1)
                  TextButton(
                    key: const Key('bucket_draw_reroll_btn'),
                    onPressed: () {
                      V3HapticsBridge.trigger('light_tap');
                      setDialogState(() {
                        BucketListItemDef next = picked;
                        for (var tries = 0; tries < 5; tries++) {
                          final cand = pending[_random.nextInt(pending.length)];
                          if (cand.id != picked.id) {
                            next = cand;
                            break;
                          }
                        }
                        picked = next;
                      });
                    },
                    child: Text(
                      '换一条',
                      style: TextStyle(color: theme.textSecondary),
                    ),
                  ),
                TextButton(
                  key: const Key('bucket_draw_set_weekly_btn'),
                  onPressed: () => Navigator.of(dCtx).pop((
                    action: 'weekly',
                    item: picked,
                  )),
                  child: Text(
                    '设为本周约定',
                    style: TextStyle(color: theme.textPrimary),
                  ),
                ),
                TextButton(
                  key: const Key('bucket_draw_light_now_btn'),
                  onPressed: () => Navigator.of(dCtx).pop((
                    action: 'light',
                    item: picked,
                  )),
                  child: Text(
                    '立刻去点亮',
                    style: TextStyle(
                      color: theme.accent,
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

    if (!mounted || result == null) return;
    if (result.action == 'weekly') {
      await widget.ritualsStore.setWeeklyPromise(
        result.item.id,
        dayKey: RitualsStore.dayKeyOf(_now),
      );
      if (!mounted) return;
      GlassToast.show(
        context,
        '已将《${result.item.title}》设为本周约定，今日现拍点亮可获「现场打卡 ✨」',
        theme: widget.theme,
        icon: Icons.auto_awesome_rounded,
      );
    } else if (result.action == 'light') {
      await _openLightUpFlow(result.item);
    }
  }

  Future<void> _openCustomItemEditor({CustomBucketItem? editing}) async {
    V3HapticsBridge.trigger('light_tap');
    final result = await showDialog<
      ({String title, String subtitle, BucketChapter chapter})
    >(
      context: context,
      builder: (dCtx) => _CustomBucketItemDialog(
        theme: widget.theme,
        editing: editing,
      ),
    );
    if (!mounted || result == null || result.title.isEmpty) return;
    if (editing == null) {
      await widget.ritualsStore.addCustomBucketItem(
        title: result.title,
        subtitle: result.subtitle,
        chapter: result.chapter,
      );
      if (mounted) {
        GlassToast.show(
          context,
          '已新增至第三卷《我们的续篇》',
          theme: widget.theme,
          icon: Icons.check_circle_outline_rounded,
        );
      }
    } else {
      await widget.ritualsStore.updateCustomBucketItem(
        editing.id,
        title: result.title,
        subtitle: result.subtitle,
        chapter: result.chapter,
      );
      if (mounted) {
        GlassToast.show(
          context,
          '已更新「${result.title}」',
          theme: widget.theme,
          icon: Icons.check_circle_outline_rounded,
        );
      }
    }
  }

  Future<void> _openItemOptionsSheet(BucketListItemDef item) async {
    V3HapticsBridge.trigger('light_tap');
    final theme = widget.theme;
    final state = widget.ritualsStore.bucketList;
    final isHidden = state.isHidden(item.id);
    CustomBucketItem? customMatch;
    if (item.isCustom) {
      for (final c in state.customItems) {
        if (c.id == item.id) {
          customMatch = c;
          break;
        }
      }
    }

    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0x661C1917),
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                color: theme.paperFrameBg,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (!state.isCompleted(item.id))
                      ListTile(
                        key: const Key('bucket_opt_set_tomorrow'),
                        leading: Icon(
                          Icons.event_available_outlined,
                          color: theme.accent,
                        ),
                        title: Text(
                          '设为明日约定',
                          style: TextStyle(color: theme.textPrimary),
                        ),
                        onTap: () => Navigator.of(sheetCtx).pop('tomorrow'),
                      ),
                    if (customMatch != null) ...<Widget>[
                      ListTile(
                        key: const Key('bucket_opt_edit_custom'),
                        leading: Icon(Icons.edit_outlined, color: theme.accent),
                        title: Text(
                          '编辑自定义小事',
                          style: TextStyle(color: theme.textPrimary),
                        ),
                        onTap: () => Navigator.of(sheetCtx).pop('edit_custom'),
                      ),
                      ListTile(
                        key: const Key('bucket_opt_delete_custom'),
                        leading: Icon(
                          Icons.delete_outline_rounded,
                          color: theme.dangerColor,
                        ),
                        title: Text(
                          '删除自定义小事',
                          style: TextStyle(color: theme.dangerColor),
                        ),
                        onTap: () =>
                            Navigator.of(sheetCtx).pop('delete_custom'),
                      ),
                    ] else
                      ListTile(
                        key: const Key('bucket_opt_toggle_hide'),
                        leading: Icon(
                          isHidden
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          color: theme.accent,
                        ),
                        title: Text(
                          isHidden ? '恢复显示此条小事' : '隐藏此条小事',
                          style: TextStyle(color: theme.textPrimary),
                        ),
                        onTap: () => Navigator.of(sheetCtx).pop('toggle_hide'),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );

    if (!mounted || action == null) return;
    if (action == 'tomorrow') {
      await widget.ritualsStore.setTomorrowPromise(item.id);
      if (mounted) {
        GlassToast.show(
          context,
          '已将《${item.title}》设为明日约定',
          theme: widget.theme,
          icon: Icons.event_available_outlined,
        );
      }
    } else if (action == 'edit_custom' && customMatch != null) {
      await _openCustomItemEditor(editing: customMatch);
    } else if (action == 'delete_custom' && customMatch != null) {
      await widget.ritualsStore.removeCustomBucketItem(customMatch.id);
      if (mounted) {
        GlassToast.show(
          context,
          '已删除「${customMatch.title}」',
          theme: widget.theme,
          icon: Icons.delete_outline_rounded,
        );
      }
    } else if (action == 'toggle_hide') {
      await widget.ritualsStore.toggleHideBucketItem(item.id);
      if (mounted) {
        GlassToast.show(
          context,
          isHidden ? '已恢复显示「${item.title}」' : '已隐藏「${item.title}」',
          theme: widget.theme,
          icon: Icons.check_circle_outline_rounded,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final vaultStore = VaultScope.maybeOf(context);
    final listenables = <Listenable>[
      widget.ritualsStore,
      widget.libraryStore,
      ?vaultStore,
    ];

    return AnimatedBuilder(
      animation: Listenable.merge(listenables),
      builder: (context, _) {
        final media = MediaQuery.of(context);
        final screenWidth = media.size.width;
        final dpr = media.devicePixelRatio;
        final bool compact = screenWidth <= 345;
        final double hPad = compact ? 14.0 : 18.0;
        final state = widget.ritualsStore.bucketList;
        final now = _now;
        final todayDoneId = widget.ritualsStore.todayCompletedItemId(now);
        final vol1DoneCount = widget.ritualsStore.volume1CompletedCount;
        final vol1Full = widget.ritualsStore.isVolume1Completed;
        final vol2Unlocked = widget.ritualsStore.isVolume2Unlocked;
        final isViewingLockedVol2 =
            _selectedVolume == BucketVolume.volume2 && !vol2Unlocked;

        final publicById = <String, LibraryPhotoEntry>{
          for (final entry in widget.libraryStore.allPhotoEntries())
            entry.photo.id: entry,
        };

        final volumeVisibleItems = LoveBucketCatalog.byVolume(
          _selectedVolume,
          state,
        );
        final totalCount = volumeVisibleItems.length;
        final completedTotal = volumeVisibleItems
            .where((item) => state.isCompleted(item.id))
            .length;
        final progressRatio = totalCount <= 0
            ? 0.0
            : (completedTotal / totalCount).clamp(0.0, 1.0);

        final volumeChapters = BucketChapter.chaptersFor(_selectedVolume);
        final activeChapter =
            _selectedChapter != null && volumeChapters.contains(_selectedChapter)
            ? _selectedChapter
            : null;

        final chapterItems = LoveBucketCatalog.byVolume(
          _selectedVolume,
          state,
          chapter: activeChapter,
          includeHidden: _showHiddenItems,
        );
        final filteredItems = chapterItems.where((item) {
          final done = state.isCompleted(item.id);
          return switch (_statusFilter) {
            _BucketStatusFilter.all => true,
            _BucketStatusFilter.completed => done,
            _BucketStatusFilter.pending => !done,
          };
        }).toList(growable: false);

        final tomorrowItem = state.tomorrowPromiseItemId == null
            ? null
            : LoveBucketCatalog.findItem(state, state.tomorrowPromiseItemId!);
        final weeklyItem = state.weeklyPromiseItemId == null
            ? null
            : LoveBucketCatalog.findItem(state, state.weeklyPromiseItemId!);

        return Scaffold(
          key: const Key('love_bucket_list_page'),
          backgroundColor: theme.canvasBase,
          body: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // 顶部极净导航栏
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 6),
                  child: Row(
                    children: <Widget>[
                      SpringPressable(
                        key: const Key('bucket_back_btn'),
                        onTap: () => Navigator.of(context).pop(),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: theme.cardSurfaceBg,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Icon(
                            Icons.arrow_back_ios_new_rounded,
                            size: 16,
                            color: theme.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          '恋爱百事志',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.sectionHeadingStyle(
                            color: theme.textPrimary,
                            fontSize: 17.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      SpringPressable(
                        key: const Key('bucket_add_custom_btn'),
                        onTap: () => _openCustomItemEditor(),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 9 : 11,
                            vertical: 6.5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.cardSurfaceBg,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.add_rounded,
                                size: 15,
                                color: theme.accent,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                '自定义',
                                style: ThemeTypography.metaStyle(
                                  color: theme.textPrimary,
                                  fontSize: 11.6,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // 三卷切换胶囊条
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 8),
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: theme.surfaceSecondary,
                      border: Border.all(
                        color: theme.cardBorderColor,
                        width: theme.cardBorderWidth,
                      ),
                    ),
                    child: Row(
                      children: BucketVolume.values.map((vol) {
                        final active = _selectedVolume == vol;
                        final showLock =
                            vol == BucketVolume.volume2 && !vol2Unlocked;
                        final showReadyDot = vol == BucketVolume.volume2 &&
                            vol1Full &&
                            !vol2Unlocked;
                        final label = switch (vol) {
                          BucketVolume.volume1 =>
                            compact ? '第一卷' : '一 · 初见烟火',
                          BucketVolume.volume2 =>
                            compact ? '第二卷' : '二 · 深海共鸣',
                          BucketVolume.volume3 =>
                            compact ? '续篇' : '三 · 续篇',
                        };
                        return Expanded(
                          child: GestureDetector(
                            key: ValueKey<String>(
                              'bucket_volume_tab_${vol.volumeNumber}',
                            ),
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              V3HapticsBridge.trigger('light_tap');
                              setState(() {
                                _selectedVolume = vol;
                                _selectedChapter = null;
                              });
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 6.5,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: active
                                    ? theme.paperFrameBg
                                    : Colors.transparent,
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  if (showLock) ...<Widget>[
                                    Icon(
                                      showReadyDot
                                          ? Icons.auto_awesome_rounded
                                          : Icons.lock_outline_rounded,
                                      size: 12,
                                      color: showReadyDot
                                          ? theme.accent
                                          : theme.textSecondary,
                                    ),
                                    const SizedBox(width: 3),
                                  ],
                                  Flexible(
                                    child: Text(
                                      label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.metaStyle(
                                        color: active
                                            ? theme.textPrimary
                                            : theme.textSecondary,
                                        fontSize: compact ? 11.2 : 11.8,
                                        fontWeight: active
                                            ? FontWeight.w600
                                            : FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      }).toList(growable: false),
                    ),
                  ),
                ),

                Expanded(
                  child: CustomScrollView(
                    physics: const BouncingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics(),
                    ),
                    slivers: <Widget>[
                      if (isViewingLockedVol2)
                        SliverToBoxAdapter(
                          child: _buildVolume2SealedPreview(
                            theme: theme,
                            hPad: hPad,
                            compact: compact,
                            vol1DoneCount: vol1DoneCount,
                            vol1Full: vol1Full,
                          ),
                        )
                      else ...<Widget>[
                        // 顶部进度与灵感抽签/战报/约定卡
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 12),
                            child: Container(
                              key: const Key('bucket_progress_card'),
                              padding: const EdgeInsets.fromLTRB(
                                16,
                                15,
                                16,
                                14,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(
                                  theme.cardRadius,
                                ),
                                color: theme.paperFrameBg,
                                border: Border.all(
                                  color: theme.cardBorderColor,
                                  width: theme.cardBorderWidth,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: <Widget>[
                                  Row(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: <Widget>[
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: <Widget>[
                                            Text(
                                              _selectedVolume.fullTitle,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: ThemeTypography.metaStyle(
                                                color: theme.accent,
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              '已点亮 $completedTotal / $totalCount',
                                              key: const Key(
                                                'bucket_progress_count_label',
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: ThemeTypography.titleStyle(
                                                color: theme.textPrimary,
                                                fontSize: compact ? 20 : 22,
                                              ).copyWith(
                                                fontFeatures: ThemeTypography
                                                    .tabularFigures,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              todayDoneId != null
                                                  ? '今日已点亮 1 件 · 把下一份心动留给明天'
                                                  : '每日限点亮 1 件 · 慢慢走过每一份仪式感',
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
                                        key: const Key(
                                          'bucket_export_poster_btn',
                                        ),
                                        onTap: () =>
                                            showBucketPosterExportSheet(
                                          context,
                                          theme: theme,
                                          libraryStore: widget.libraryStore,
                                          ritualsStore: widget.ritualsStore,
                                        ),
                                        borderRadius: 999,
                                        rippleColor: theme.accent,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 6.5,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius:
                                                BorderRadius.circular(999),
                                            color: theme.surfaceSecondary,
                                            border: Border.all(
                                              color: theme.cardBorderColor,
                                              width: theme.cardBorderWidth,
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: <Widget>[
                                              Icon(
                                                Icons.ios_share_rounded,
                                                size: 13.5,
                                                color: theme.accent,
                                              ),
                                              const SizedBox(width: 4),
                                              Text(
                                                '战报',
                                                style: ThemeTypography.metaStyle(
                                                  color: theme.textPrimary,
                                                  fontSize: 11.4,
                                                  fontWeight: FontWeight.w500,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 11),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(99),
                                    child: Container(
                                      height: 6,
                                      color: theme.surfaceSecondary,
                                      alignment: Alignment.centerLeft,
                                      child: AnimatedFractionallySizedBox(
                                        duration:
                                            AppMotion.reduceMotionOf(context)
                                                ? Duration.zero
                                                : const Duration(
                                                    milliseconds: 280,
                                                  ),
                                        curve: Curves.easeOutCubic,
                                        widthFactor: progressRatio,
                                        child: Container(color: theme.accent),
                                      ),
                                    ),
                                  ),
                                  if (tomorrowItem != null ||
                                      weeklyItem != null) ...<Widget>[
                                    const SizedBox(height: 10),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: <Widget>[
                                        if (weeklyItem != null)
                                          _buildPromiseChip(
                                            key: const Key(
                                              'bucket_weekly_promise_chip',
                                            ),
                                            prefix: '本周约定',
                                            item: weeklyItem,
                                            theme: theme,
                                            onTap: () =>
                                                _openLightUpFlow(weeklyItem),
                                          ),
                                        if (tomorrowItem != null)
                                          _buildPromiseChip(
                                            key: const Key(
                                              'bucket_tomorrow_promise_chip',
                                            ),
                                            prefix: '明日约定',
                                            item: tomorrowItem,
                                            theme: theme,
                                            onTap: () =>
                                                _openLightUpFlow(tomorrowItem),
                                          ),
                                      ],
                                    ),
                                  ],
                                  if (_selectedVolume == BucketVolume.volume1 &&
                                      vol1Full &&
                                      !vol2Unlocked) ...<Widget>[
                                    const SizedBox(height: 10),
                                    SpringPressable(
                                      key: const Key(
                                        'bucket_banner_unlock_vol2_btn',
                                      ),
                                      onTap: _showVolume2UnlockCeremonyDialog,
                                      borderRadius: 14,
                                      rippleColor: theme.accent,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 9,
                                        ),
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(14),
                                          color: theme.accent.withValues(
                                            alpha: theme.isLight ? 0.12 : 0.22,
                                          ),
                                          border: Border.all(
                                            color: theme.accent.withValues(
                                              alpha: 0.4,
                                            ),
                                            width: theme.cardBorderWidth,
                                          ),
                                        ),
                                        child: Row(
                                          children: <Widget>[
                                            Icon(
                                              Icons.auto_awesome_rounded,
                                              size: 15,
                                              color: theme.accent,
                                            ),
                                            const SizedBox(width: 6),
                                            Expanded(
                                              child: Text(
                                                '第一卷 100/100 达成！点击启封第二卷《深海与共鸣》',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: ThemeTypography.metaStyle(
                                                  color: theme.textPrimary,
                                                  fontSize: 11.6,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                            Icon(
                                              Icons.chevron_right_rounded,
                                              size: 16,
                                              color: theme.accent,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 11),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: <Widget>[
                                      SpringPressable(
                                        key: const Key(
                                          'bucket_inspiration_draw_btn',
                                        ),
                                        onTap: _openInspirationDrawDialog,
                                        borderRadius: 999,
                                        rippleColor: theme.accent,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 11,
                                            vertical: 6,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius:
                                                BorderRadius.circular(999),
                                            color: theme.accent.withValues(
                                              alpha: theme.isLight ? 0.12 : 0.22,
                                            ),
                                            border: Border.all(
                                              color: theme.accent.withValues(
                                                alpha: 0.35,
                                              ),
                                              width: theme.cardBorderWidth,
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: <Widget>[
                                              Icon(
                                                Icons.auto_awesome_outlined,
                                                size: 14,
                                                color: theme.accent,
                                              ),
                                              const SizedBox(width: 4),
                                              Text(
                                                '今日灵感抽签',
                                                style: ThemeTypography.metaStyle(
                                                  color: theme.accent,
                                                  fontSize: 11.6,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      for (final f
                                          in _BucketStatusFilter.values)
                                        _buildStatusPill(f, theme),
                                      if (state.hiddenIds.isNotEmpty)
                                        GestureDetector(
                                          key: const Key(
                                            'bucket_toggle_hidden_btn',
                                          ),
                                          onTap: () => setState(
                                            () => _showHiddenItems =
                                                !_showHiddenItems,
                                          ),
                                          child: Text(
                                            _showHiddenItems
                                                ? '收起已隐藏'
                                                : '已隐藏(${state.hiddenIds.length})',
                                            style: ThemeTypography.metaStyle(
                                              color: theme.textSecondary,
                                              fontSize: 11.2,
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

                        // 篇章横滑切换胶囊（第三卷隐藏）
                        if (_selectedVolume != BucketVolume.volume3)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: SizedBox(
                                height: 34,
                                child: ListView(
                                  scrollDirection: Axis.horizontal,
                                  physics: const BouncingScrollPhysics(),
                                  padding: EdgeInsets.symmetric(
                                    horizontal: hPad,
                                  ),
                                  children: <Widget>[
                                    _buildChapterChip(null, '全部篇章', theme),
                                    for (final ch
                                        in volumeChapters) ...<Widget>[
                                      const SizedBox(width: 8),
                                      _buildChapterChip(ch, ch.label, theme),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),

                        // 卡片成就墙
                        if (filteredItems.isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      _selectedVolume == BucketVolume.volume3
                                          ? '第三卷《我们的续篇》还空着，写下属于你们的专属小事吧'
                                          : '当前筛选下暂无条目',
                                      textAlign: TextAlign.center,
                                      style: ThemeTypography.metaStyle(
                                        color: theme.textSecondary,
                                        fontSize: 13,
                                      ),
                                    ),
                                    if (_selectedVolume ==
                                        BucketVolume.volume3) ...<Widget>[
                                      const SizedBox(height: 12),
                                      SpringPressable(
                                        onTap: () => _openCustomItemEditor(),
                                        borderRadius: 999,
                                        rippleColor: theme.accent,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 16,
                                            vertical: 8,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius:
                                                BorderRadius.circular(999),
                                            color: theme.controlActiveBg,
                                          ),
                                          child: Text(
                                            '+ 写下第一条续篇心愿',
                                            style: ThemeTypography.metaStyle(
                                              color: theme.controlActiveFg,
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          )
                        else
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 24),
                            sliver: SliverGrid.builder(
                              itemCount: filteredItems.length,
                              gridDelegate:
                                  SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 2,
                                crossAxisSpacing: 10,
                                mainAxisSpacing: 10,
                                childAspectRatio: compact ? 0.70 : 0.76,
                              ),
                              itemBuilder: (context, index) {
                                final item = filteredItems[index];
                                final rec = state.completionOf(item.id);
                                final isHidden = state.isHidden(item.id);
                                final resolved = rec == null
                                    ? (
                                        state: _BucketPhotoVisualState.none,
                                        entry: null,
                                      )
                                    : _resolvePhotoState(
                                        rec,
                                        publicById,
                                        vaultStore,
                                      );
                                return _BucketAchievementCard(
                                  key: ValueKey<String>(
                                    'bucket_card_${item.id}',
                                  ),
                                  item: item,
                                  record: rec,
                                  isHidden: isHidden,
                                  isTodayCompleted: todayDoneId == item.id,
                                  isTomorrowPromise:
                                      state.tomorrowPromiseItemId == item.id,
                                  isWeeklyPromise:
                                      state.weeklyPromiseItemId == item.id,
                                  photoState: resolved.state,
                                  photoEntry: resolved.entry,
                                  theme: theme,
                                  screenWidth: screenWidth,
                                  dpr: dpr,
                                  onTap: () {
                                    if (rec == null) {
                                      _openLightUpFlow(item);
                                    } else {
                                      _openCompletedDetailSheet(
                                        item,
                                        rec,
                                        resolved.state,
                                        resolved.entry,
                                      );
                                    }
                                  },
                                  onLongPress: () =>
                                      _openItemOptionsSheet(item),
                                );
                              },
                            ),
                          ),
                      ],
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

  Widget _buildPromiseChip({
    required Key key,
    required String prefix,
    required BucketListItemDef item,
    required AdaptivePhotoTheme theme,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      key: key,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: theme.surfaceSecondary,
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              prefix,
              style: ThemeTypography.metaStyle(
                color: theme.accent,
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: theme.textPrimary,
                  fontSize: 10.8,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVolume2SealedPreview({
    required AdaptivePhotoTheme theme,
    required double hPad,
    required bool compact,
    required int vol1DoneCount,
    required bool vol1Full,
  }) {
    final ratio = (vol1DoneCount / LoveBucketCatalog.volume1.length).clamp(
      0.0,
      1.0,
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(
            key: const Key('bucket_volume2_seal_card'),
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(theme.cardRadius),
              color: theme.paperFrameBg,
              border: Border.all(
                color: vol1Full
                    ? theme.accent.withValues(alpha: 0.5)
                    : theme.cardBorderColor,
                width: vol1Full ? 1.0 : theme.cardBorderWidth,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: theme.accent.withValues(
                      alpha: theme.isLight ? 0.12 : 0.22,
                    ),
                    border: Border.all(
                      color: theme.accent.withValues(alpha: 0.42),
                      width: 0.8,
                    ),
                  ),
                  child: Icon(
                    vol1Full
                        ? Icons.auto_awesome_rounded
                        : Icons.lock_outline_rounded,
                    size: 26,
                    color: theme.accent,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '第二卷《深海与共鸣》',
                  textAlign: TextAlign.center,
                  style: AppTheme.albumTitleStyle.copyWith(
                    fontSize: compact ? 19 : 21,
                    color: theme.textPrimary,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  vol1Full
                      ? '第一卷 100 / 100 已圆满达成 · 可随时启封进阶 100 件'
                      : '第一卷完成 100 / 100 后启封解锁（NO.101–NO.200）',
                  textAlign: TextAlign.center,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: <Widget>[
                    Text(
                      '第一卷解锁进度',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.4,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '$vol1DoneCount / 100',
                      key: const Key('bucket_volume2_progress_label'),
                      style: ThemeTypography.metaStyle(
                        color: theme.accent,
                        fontSize: 12.2,
                        fontWeight: FontWeight.w600,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: Container(
                    height: 6,
                    color: theme.surfaceSecondary,
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: ratio,
                      child: Container(color: theme.accent),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                if (vol1Full)
                  SpringPressable(
                    key: const Key('bucket_unlock_volume2_btn'),
                    onTap: _showVolume2UnlockCeremonyDialog,
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.controlActiveBg,
                      ),
                      child: Text(
                        '启封第二卷 · 进阶 100 件',
                        style: ThemeTypography.bodyStyle(
                          color: theme.controlActiveFg,
                          fontSize: 13.8,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  )
                else
                  SpringPressable(
                    onTap: () {
                      V3HapticsBridge.trigger('light_tap');
                      setState(() {
                        _selectedVolume = BucketVolume.volume1;
                        _selectedChapter = null;
                      });
                    },
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 9,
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
                        '回到第一卷继续点亮',
                        style: ThemeTypography.metaStyle(
                          color: theme.textPrimary,
                          fontSize: 12.2,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '五大进阶篇章预览（共 100 件高深度挑战）',
            style: ThemeTypography.metaStyle(
              color: theme.textSecondary,
              fontSize: 11.8,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          for (final chapter in BucketChapter.volume2Chapters) ...<Widget>[
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                color: theme.cardSurfaceBg,
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.lock_outline_rounded,
                    size: 16,
                    color: theme.textSecondary.withValues(alpha: 0.65),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          chapter.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.bodyStyle(
                            color: theme.textPrimary,
                            fontSize: 13.4,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          chapter.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 11.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '20 件',
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 11,
                    ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildChapterChip(
    BucketChapter? chapter,
    String label,
    AdaptivePhotoTheme theme,
  ) {
    final active = _selectedChapter == chapter;
    return SpringPressable(
      key: ValueKey<String>(
        'bucket_chapter_${chapter?.storageKey ?? 'all'}',
      ),
      onTap: () {
        V3HapticsBridge.trigger('light_tap');
        setState(() => _selectedChapter = chapter);
      },
      borderRadius: 999,
      rippleColor: theme.accent,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: active ? theme.controlActiveBg : theme.cardSurfaceBg,
          border: Border.all(
            color: active ? theme.controlActiveBg : theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: Text(
          label,
          style: ThemeTypography.metaStyle(
            color: active ? theme.controlActiveFg : theme.textPrimary,
            fontSize: 11.8,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _buildStatusPill(
    _BucketStatusFilter filter,
    AdaptivePhotoTheme theme,
  ) {
    final active = _statusFilter == filter;
    final label = switch (filter) {
      _BucketStatusFilter.all => '全部',
      _BucketStatusFilter.completed => '已点亮',
      _BucketStatusFilter.pending => '待打卡',
    };
    return GestureDetector(
      key: ValueKey<String>('bucket_status_${filter.name}'),
      onTap: () {
        V3HapticsBridge.trigger('light_tap');
        setState(() => _statusFilter = filter);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: active ? theme.controlActiveBg : theme.surfaceSecondary,
        ),
        child: Text(
          label,
          style: ThemeTypography.metaStyle(
            color: active ? theme.controlActiveFg : theme.textSecondary,
            fontSize: 11,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

class _CustomBucketItemDialog extends StatefulWidget {
  const _CustomBucketItemDialog({
    required this.theme,
    this.editing,
  });

  final AdaptivePhotoTheme theme;
  final CustomBucketItem? editing;

  @override
  State<_CustomBucketItemDialog> createState() =>
      _CustomBucketItemDialogState();
}

class _CustomBucketItemDialogState extends State<_CustomBucketItemDialog> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _subCtrl;
  late BucketChapter _selectedChapter;

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: widget.editing?.title ?? '');
    _subCtrl = TextEditingController(text: widget.editing?.subtitle ?? '');
    _selectedChapter = widget.editing?.chapter ?? BucketChapter.milestones;
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _subCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    return AlertDialog(
      key: const Key('bucket_custom_editor_dialog'),
      backgroundColor: theme.paperFrameBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      title: Text(
        widget.editing == null ? '新增续篇小事' : '编辑自定义小事',
        style: ThemeTypography.sectionHeadingStyle(
          color: theme.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TextField(
              key: const Key('bucket_custom_title_input'),
              controller: _titleCtrl,
              maxLength: 32,
              style: TextStyle(color: theme.textPrimary, fontSize: 14),
              decoration: InputDecoration(
                labelText: '小事标题',
                labelStyle: TextStyle(color: theme.textSecondary),
                hintText: '例如：一起去冰岛追极光',
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              key: const Key('bucket_custom_subtitle_input'),
              controller: _subCtrl,
              maxLength: 50,
              style: TextStyle(color: theme.textPrimary, fontSize: 13.5),
              decoration: InputDecoration(
                labelText: '心愿副标（选填）',
                labelStyle: TextStyle(color: theme.textSecondary),
                hintText: '写一句只属于你们的期待',
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: BucketChapter.volume1Chapters.map((ch) {
                final active = _selectedChapter == ch;
                return GestureDetector(
                  onTap: () => setState(() => _selectedChapter = ch),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: active
                          ? theme.controlActiveBg
                          : theme.surfaceSecondary,
                    ),
                    child: Text(
                      ch.label,
                      style: ThemeTypography.metaStyle(
                        color: active
                            ? theme.controlActiveFg
                            : theme.textPrimary,
                        fontSize: 11.2,
                      ),
                    ),
                  ),
                );
              }).toList(growable: false),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(
            '取消',
            style: TextStyle(color: theme.textSecondary),
          ),
        ),
        TextButton(
          key: const Key('bucket_custom_save_btn'),
          onPressed: () {
            final clean = _titleCtrl.text.trim();
            if (clean.isEmpty) return;
            Navigator.of(context).pop((
              title: clean,
              subtitle: _subCtrl.text.trim(),
              chapter: _selectedChapter,
            ));
          },
          child: Text(
            '保存',
            style: TextStyle(
              color: theme.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _BucketAchievementCard extends StatelessWidget {
  const _BucketAchievementCard({
    super.key,
    required this.item,
    required this.record,
    required this.isHidden,
    required this.isTodayCompleted,
    required this.isTomorrowPromise,
    required this.isWeeklyPromise,
    required this.photoState,
    required this.photoEntry,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.onTap,
    required this.onLongPress,
  });

  final BucketListItemDef item;
  final BucketCompletionRecord? record;
  final bool isHidden;
  final bool isTodayCompleted;
  final bool isTomorrowPromise;
  final bool isWeeklyPromise;
  final _BucketPhotoVisualState photoState;
  final LibraryPhotoEntry? photoEntry;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final completed = record != null;

    return GestureDetector(
      onLongPress: onLongPress,
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 16,
        pressedScale: 0.975,
        rippleColor: theme.accent,
        child: Opacity(
          opacity: isHidden ? 0.55 : 1.0,
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              color: completed ? theme.paperFrameBg : theme.cardSurfaceBg,
              border: Border.all(
                color: completed
                    ? theme.accent.withValues(alpha: 0.42)
                    : theme.cardBorderColor,
                width: completed ? 0.9 : theme.cardBorderWidth,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Text(
                      item.codeLabel,
                      style: ThemeTypography.metaStyle(
                        color: completed ? theme.accent : theme.textSecondary,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                    const Spacer(),
                    if (record?.isLiveOnSite == true)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1.5,
                        ),
                        margin: const EdgeInsets.only(right: 4),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: const Color(0xFFD4A24C)
                              .withValues(alpha: 0.20),
                        ),
                        child: Text(
                          '现场 ✨',
                          style: ThemeTypography.metaStyle(
                            color: theme.isLight
                                ? const Color(0xFF946616)
                                : const Color(0xFFF3CF88),
                            fontSize: 8.8,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      )
                    else if (isTodayCompleted)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Text(
                          '今日',
                          style: ThemeTypography.metaStyle(
                            color: theme.accent,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      )
                    else if (isWeeklyPromise || isTomorrowPromise)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Text(
                          isWeeklyPromise ? '本周约' : '明日约',
                          style: ThemeTypography.metaStyle(
                            color: theme.accent,
                            fontSize: 9.2,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    Icon(
                      completed
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      size: 15,
                      color: completed
                          ? theme.accent
                          : theme.textSecondary.withValues(alpha: 0.45),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(child: _buildVisualSlot()),
                const SizedBox(height: 8),
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 12.8,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  completed && record!.note.trim().isNotEmpty
                      ? record!.note.trim()
                      : item.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 10.6,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVisualSlot() {
    if (record == null) {
      return Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(11),
          color: theme.surfaceSecondary.withValues(
            alpha: theme.isLight ? 0.55 : 0.42,
          ),
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.add_photo_alternate_outlined,
              size: 20,
              color: theme.textSecondary.withValues(alpha: 0.65),
            ),
            const SizedBox(height: 4),
            Text(
              '点亮瞬间',
              style: ThemeTypography.metaStyle(
                color: theme.textSecondary.withValues(alpha: 0.72),
                fontSize: 10.5,
              ),
            ),
          ],
        ),
      );
    }

    if (photoState == _BucketPhotoVisualState.publicPhoto &&
        photoEntry != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(11),
        child: Image(
          image: PhotoImageProviders.stillForTier(
            photoEntry!.photo.assetPath,
            tier: PhotoDecodeTier.microGrid,
            logicalScreenWidth: screenWidth * 0.45,
            devicePixelRatio: dpr,
            isAnimated: photoEntry!.photo.isAnimatedImage,
          ),
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _buildTextDegradedBadge(
            icon: Icons.auto_awesome_outlined,
            label: '已纪念 · 待补选照片',
            keyName: 'bucket_degraded_badge_${item.id}',
          ),
        ),
      );
    }

    if (photoState == _BucketPhotoVisualState.vaultSealed) {
      return _buildTextDegradedBadge(
        icon: Icons.lock_outline_rounded,
        label: '已点亮 · 暗室珍藏',
        keyName: 'bucket_vault_seal_${item.id}',
      );
    }

    if (photoState == _BucketPhotoVisualState.deletedDegraded) {
      return _buildTextDegradedBadge(
        icon: Icons.auto_awesome_outlined,
        label: '已纪念 · 待补选照片',
        keyName: 'bucket_degraded_badge_${item.id}',
      );
    }

    return _buildTextDegradedBadge(
      icon: Icons.favorite_outline_rounded,
      label: '已文字纪念',
      keyName: 'bucket_text_done_${item.id}',
    );
  }

  Widget _buildTextDegradedBadge({
    required IconData icon,
    required String label,
    required String keyName,
  }) {
    return Container(
      key: ValueKey<String>(keyName),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(11),
        color: theme.accent.withValues(alpha: theme.isLight ? 0.08 : 0.16),
        border: Border.all(
          color: theme.accent.withValues(alpha: 0.28),
          width: theme.cardBorderWidth,
        ),
      ),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 18, color: theme.accent),
          const SizedBox(height: 5),
          Text(
            label,
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.metaStyle(
              color: theme.textPrimary,
              fontSize: 10.6,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

class _BucketQuickLightSheetBody extends StatefulWidget {
  const _BucketQuickLightSheetBody({
    required this.hostContext,
    required this.theme,
    required this.libraryStore,
    required this.ritualsStore,
    required this.entry,
  });

  final BuildContext hostContext;
  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final RitualsStore ritualsStore;
  final LibraryPhotoEntry entry;

  @override
  State<_BucketQuickLightSheetBody> createState() =>
      _BucketQuickLightSheetBodyState();
}

class _BucketQuickLightSheetBodyState
    extends State<_BucketQuickLightSheetBody> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<BucketListItemDef> _orderedCandidates() {
    final state = widget.ritualsStore.bucketList;
    final all = LoveBucketCatalog.mergedItems(state);
    final q = _query.trim().toLowerCase();
    final photo = widget.entry.photo;
    final haystack =
        '${photo.caption} ${photo.location} ${photo.weatherTag} ${widget.entry.album.title}'
            .toLowerCase();

    final scored = <({BucketListItemDef item, int score, bool done})>[];
    for (final item in all) {
      if (q.isNotEmpty &&
          !item.title.toLowerCase().contains(q) &&
          !item.subtitle.toLowerCase().contains(q) &&
          !item.codeLabel.toLowerCase().contains(q)) {
        continue;
      }
      var score = 0;
      for (final tag in item.suggestedVisionTags) {
        final cat = VisionCategory.fromTag(tag);
        if ((cat != null && photo.matchesVisionCategory(cat)) ||
            photo.effectiveAutoTags.contains(tag)) {
          score += 4;
        }
      }
      for (final kw in item.suggestedKeywords) {
        if (haystack.contains(kw.toLowerCase())) {
          score += 2;
        }
      }
      scored.add((
        item: item,
        score: score,
        done: state.isCompleted(item.id),
      ));
    }

    scored.sort((a, b) {
      if (a.done != b.done) return a.done ? 1 : -1;
      final diff = b.score.compareTo(a.score);
      if (diff != 0) return diff;
      return a.item.number.compareTo(b.item.number);
    });
    return scored.map((e) => e.item).toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final media = MediaQuery.of(context);
    final maxH = (media.size.height - media.viewInsets.bottom - 24).clamp(
      280.0,
      media.size.height * 0.82,
    );
    final candidates = _orderedCandidates();
    final state = widget.ritualsStore.bucketList;
    final boundItemId = widget.ritualsStore.findItemBoundToPhoto(
      widget.entry.photo.id,
    );
    final boundTitle = boundItemId == null
        ? null
        : (LoveBucketCatalog.findItem(state, boundItemId)?.title ?? boundItemId);

    return Padding(
      padding: EdgeInsets.fromLTRB(10, 0, 10, media.viewInsets.bottom + 10),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: Container(
          key: const Key('bucket_quick_light_sheet'),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          decoration: BoxDecoration(
            color: theme.paperFrameBg,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '用这张照片点亮恋爱小事',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.sectionHeadingStyle(
                          color: theme.textPrimary,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    SpringPressable(
                      onTap: () => Navigator.of(context).pop(),
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: theme.surfaceSecondary,
                        ),
                        child: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: theme.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                if (boundTitle != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      color: theme.accent.withValues(
                        alpha: theme.isLight ? 0.10 : 0.20,
                      ),
                    ),
                    child: Text(
                      '这张照片已点亮《$boundTitle》，每张照片仅限绑定 1 件小事',
                      style: ThemeTypography.metaStyle(
                        color: theme.textPrimary,
                        fontSize: 11.4,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Container(
                  height: 38,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.cardSurfaceBg,
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: theme.cardBorderWidth,
                    ),
                  ),
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (v) => setState(() => _query = v),
                    style: TextStyle(color: theme.textPrimary, fontSize: 13.5),
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: '搜索想点亮的小事…',
                      hintStyle: TextStyle(
                        color: theme.textSecondary.withValues(alpha: 0.7),
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: candidates.length,
                    separatorBuilder: (_, _) =>
                        Divider(height: 1, color: theme.dividerColor),
                    itemBuilder: (context, idx) {
                      final item = candidates[idx];
                      final done = state.isCompleted(item.id);
                      return ListTile(
                        key: ValueKey<String>('bucket_quick_item_${item.id}'),
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 2,
                          vertical: 2,
                        ),
                        leading: Text(
                          item.codeLabel,
                          style: ThemeTypography.metaStyle(
                            color: done ? theme.textSecondary : theme.accent,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ).copyWith(
                            fontFeatures: ThemeTypography.tabularFigures,
                          ),
                        ),
                        title: Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.bodyStyle(
                            color: theme.textPrimary,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        trailing: Icon(
                          done
                              ? Icons.check_circle_rounded
                              : Icons.add_circle_outline_rounded,
                          size: 18,
                          color: done ? theme.textSecondary : theme.accent,
                        ),
                        onTap: () async {
                          final now = DateTime.now();
                          final alreadyBound = widget.ritualsStore
                              .findItemBoundToPhoto(
                            widget.entry.photo.id,
                            excludeItemId: item.id,
                          );
                          if (alreadyBound != null) {
                            final title = LoveBucketCatalog.findItem(
                              state,
                              alreadyBound,
                            )?.title;
                            GlassToast.show(
                              context,
                              '这张照片已点亮《${title ?? alreadyBound}》，换一张专属瞬间吧',
                              theme: theme,
                              icon: Icons.photo_library_outlined,
                            );
                            return;
                          }
                          if (!done &&
                              !widget.ritualsStore.canCompleteToday(
                                item.id,
                                now,
                              )) {
                            final rem = _formatCountdownHhMm(
                              widget.ritualsStore
                                  .remainingDurationUntilTomorrow(now),
                            );
                            GlassToast.show(
                              context,
                              '今天已经点亮过 1 件小事啦 · 距明日可打卡还剩 $rem',
                              theme: theme,
                              icon: Icons.hourglass_bottom_rounded,
                            );
                            return;
                          }
                          await widget.ritualsStore.completeBucketItem(
                            itemId: item.id,
                            photoId: widget.entry.photo.id,
                            albumId: widget.entry.album.albumId,
                            photoPathSnapshot: widget.entry.photo.assetPath,
                            note: widget.entry.photo.caption.trim().isNotEmpty
                                ? widget.entry.photo.caption.trim()
                                : '把这一帧温柔瞬间收进恋爱百事志',
                            locationLabel: widget.entry.photo.location,
                            now: now,
                          );
                          if (!context.mounted) return;
                          Navigator.of(context).pop();
                          if (widget.hostContext.mounted) {
                            V3HapticsBridge.trigger('heart_bloom');
                            GlassToast.show(
                              widget.hostContext,
                              '已用这张照片点亮「${item.title}」',
                              theme: theme,
                              icon: Icons.auto_awesome_rounded,
                            );
                          }
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
