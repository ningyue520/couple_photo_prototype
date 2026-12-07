import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../config/test_lab_flags.dart';
import '../data/love_bucket_list_catalog.dart';
import '../models/bucket_list_model.dart';
import '../models/couple_space_model.dart';
import '../models/time_capsule_model.dart';
import '../models/vision_cluster_model.dart';
import '../services/album_library_store.dart';
import '../services/haptics_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/offline_vision_service.dart';
import '../services/rituals_store.dart';
import '../services/sound_service.dart';
import '../services/sync/couple_space_store.dart';
import '../services/vault_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/bucket_photo_picker_sheet.dart';
import '../widgets/bucket_poster_export_sheet.dart';
import '../widgets/couple_postcard_exchange_panel.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/lazy_layout_helpers.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/stacked_metadata_pills.dart';
import '../widgets/wax_envelope_reveal_dialog.dart';
import 'photo_viewer_page.dart';
import 'time_frame_camera_page.dart';

/// 打开《恋爱百事志》照片点亮成就墙独立二级页（档位 A 零剧透彩蛋体系 + 每日限 1 件 + 见证票根）。
Future<void> openLoveBucketListPage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  required RitualsStore ritualsStore,
  OfflineVisionService? visionService,
  CoupleSpaceStore? coupleSpaceStore,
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
        coupleSpaceStore: coupleSpaceStore,
      ),
    ),
  );
}

bool _bucketQuickLightSheetOpen = false;

/// 供看图页「更多 -> 点亮恋爱小事」使用的快捷点亮面板（同步执行每日限 1 件与一图限绑 1 件校验）。
Future<void> showBucketQuickLightSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required RitualsStore ritualsStore,
  required LibraryPhotoEntry entry,
  CoupleSpaceStore? coupleSpaceStore,
}) async {
  if (_bucketQuickLightSheetOpen || !context.mounted) return;
  if (ModalRoute.of(context)?.isCurrent != true) return;
  _bucketQuickLightSheetOpen = true;
  try {
    V3HapticsBridge.trigger('light_tap');
    if (!ritualsStore.isLoaded) {
      await ritualsStore.load().catchError((Object _) {});
      if (!context.mounted) return;
    }
    if (ModalRoute.of(context)?.isCurrent != true) return;
    await showGalleryModalSheet<void>(
      context: context,
      theme: theme,
      showDragHandle: false,
      contentPadding: EdgeInsets.zero,
      maxHeightFactor: 0.90,
      builder: (sheetCtx) => _BucketQuickLightSheetBody(
        hostContext: context,
        theme: theme,
        libraryStore: libraryStore,
        ritualsStore: ritualsStore,
        entry: entry,
        coupleSpaceStore: coupleSpaceStore,
      ),
    );
  } finally {
    _bucketQuickLightSheetOpen = false;
  }
}

void _safePopRoute<T>(BuildContext ctx, [T? result]) {
  if (!ctx.mounted) return;
  if (ModalRoute.of(ctx)?.isCurrent == true) {
    Navigator.of(ctx).pop<T>(result);
  }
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
    this.coupleSpaceStore,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final RitualsStore ritualsStore;
  final OfflineVisionService? visionService;

  /// 可选时钟注入（便于测试校验自然日与倒计时）。
  final DateTime Function()? clock;

  /// V11.0 可选双人实时共管仓库（已配对时在打卡详情嵌入双视角感言卡；单人态 0 变化）。
  final CoupleSpaceStore? coupleSpaceStore;

  /// 仅供测试重置会话内视图偏好至默认照片画廊墙（2B）。
  @visibleForTesting
  static void resetViewModePreferenceForTest() {
    _LoveBucketListPageState._lastPreferredListView = false;
  }

  @override
  State<LoveBucketListPage> createState() => _LoveBucketListPageState();
}

class _LoveBucketListPageState extends State<LoveBucketListPage> {
  static bool _lastPreferredListView = false;

  BucketVolume _selectedVolume = BucketVolume.volume1;
  BucketChapter? _selectedChapter;
  _BucketStatusFilter _statusFilter = _BucketStatusFilter.all;
  bool _useListView = false;
  final ValueNotifier<String?> _expandedMetadataItemId = ValueNotifier<String?>(
    null,
  );
  bool _showHiddenItems = false;
  bool _didAutoPromptCeremony = false;
  bool _ceremonyOpen = false;
  bool _modalSheetOpen = false;
  final math.Random _random = math.Random();
  final ScrollController _scrollController = ScrollController();
  VaultStore? _boundVaultStore;
  int _vaultRevision = 0;
  late Listenable _mergedListenable;

  // 记忆化缓存：按 revision / 筛选条件缓存 publicById、vaultIdSet 与过滤条目，
  // 杜绝点胶囊展开或状态刷新时 O(P) 重建全库 Map 与 O(N×V) 线性扫描暗室条目。
  int _cachedPublicLibRev = -1;
  Map<String, LibraryPhotoEntry> _cachedPublicById =
      const <String, LibraryPhotoEntry>{};
  VaultStore? _cachedVaultStoreRef;
  int _cachedVaultRev = -1;
  Set<String> _cachedVaultIdSet = const <String>{};
  Object? _cachedFilterStateRef;
  BucketVolume? _cachedFilterVolume;
  BucketChapter? _cachedFilterChapter;
  _BucketStatusFilter? _cachedFilterStatus;
  bool? _cachedFilterShowHidden;
  List<BucketListItemDef> _cachedVolumeVisibleItems =
      const <BucketListItemDef>[];
  int _cachedCompletedTotal = 0;
  int _cachedHiddenInVolumeCount = 0;
  int _cachedHiddenInChapterCount = 0;
  List<BucketListItemDef> _cachedFilteredItems = const <BucketListItemDef>[];

  OfflineVisionService get _vision =>
      widget.visionService ?? OfflineVisionService.instance;

  DateTime get _now => (widget.clock ?? DateTime.now)();

  AdaptivePhotoTheme get _liveTheme => AdaptivePhotoTheme.fromGalleryTheme(
    themeId: widget.libraryStore.effectiveGalleryTheme(),
    ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
  );

  Listenable _buildMergedListenable() {
    return Listenable.merge(<Listenable>[
      widget.ritualsStore,
      widget.libraryStore,
      ?_boundVaultStore,
      ?widget.coupleSpaceStore,
    ]);
  }

  @override
  void initState() {
    super.initState();
    _useListView = _lastPreferredListView;
    _mergedListenable = _buildMergedListenable();
    widget.ritualsStore.addListener(_onRitualsChanged);
    if (!widget.ritualsStore.isLoaded) {
      unawaited(widget.ritualsStore.load().catchError((Object _) {}));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _maybeAutoPromptHiddenChapterCeremony();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final resolvedVault = VaultScope.maybeOf(context);
    if (!identical(_boundVaultStore, resolvedVault)) {
      _boundVaultStore?.removeListener(_onVaultChanged);
      _boundVaultStore = resolvedVault;
      _boundVaultStore?.addListener(_onVaultChanged);
      _vaultRevision++;
      _mergedListenable = _buildMergedListenable();
    }
  }

  void _onVaultChanged() {
    _vaultRevision++;
  }

  @override
  void didUpdateWidget(covariant LoveBucketListPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.ritualsStore, widget.ritualsStore)) {
      oldWidget.ritualsStore.removeListener(_onRitualsChanged);
      widget.ritualsStore.addListener(_onRitualsChanged);
      _cachedFilterStateRef = null;
    }
    if (!identical(oldWidget.libraryStore, widget.libraryStore)) {
      _cachedPublicLibRev = -1;
      _cachedPublicById = const <String, LibraryPhotoEntry>{};
    }
    if (!identical(oldWidget.ritualsStore, widget.ritualsStore) ||
        !identical(oldWidget.libraryStore, widget.libraryStore) ||
        !identical(oldWidget.coupleSpaceStore, widget.coupleSpaceStore)) {
      _mergedListenable = _buildMergedListenable();
    }
  }

  @override
  void dispose() {
    widget.ritualsStore.removeListener(_onRitualsChanged);
    _boundVaultStore?.removeListener(_onVaultChanged);
    _expandedMetadataItemId.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onRitualsChanged() {
    if (!mounted) return;
    if (widget.ritualsStore.isVolume1Completed &&
        !widget.ritualsStore.isVolume2Unlocked &&
        !_didAutoPromptCeremony &&
        !_ceremonyOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _maybeAutoPromptHiddenChapterCeremony();
      });
    }
  }

  void _maybeAutoPromptHiddenChapterCeremony() {
    if (!mounted || _didAutoPromptCeremony || _ceremonyOpen) return;
    if (!widget.ritualsStore.isLoaded) return;
    if (widget.ritualsStore.isVolume1Completed &&
        !widget.ritualsStore.isVolume2Unlocked) {
      _didAutoPromptCeremony = true;
      unawaited(_showVolume2UnlockCeremonyOverlay());
    }
  }

  static bool _isVaultLikePath(String? path) {
    if (path == null) return false;
    final lower = path.trim().replaceAll('\\', '/').toLowerCase();
    return lower.contains('/private_vault/') ||
        lower.contains('/vault_media/') ||
        lower.contains('/vault_thumbs/') ||
        lower.endsWith('.wyv') ||
        lower.endsWith('.wyvm');
  }

  static bool _isVaultLikeAlbumId(String? albumId) {
    if (albumId == null) return false;
    final lower = albumId.trim().toLowerCase();
    return lower == '__vault__' ||
        lower.startsWith('vault_') ||
        lower.contains('private_vault');
  }

  Map<String, LibraryPhotoEntry> _resolveMemoizedPublicById() {
    final int libRev = widget.libraryStore.libraryRevision;
    if (libRev == _cachedPublicLibRev) {
      return _cachedPublicById;
    }
    _cachedPublicLibRev = libRev;
    _cachedPublicById = <String, LibraryPhotoEntry>{
      for (final entry in widget.libraryStore.allPhotoEntries())
        entry.photo.id: entry,
    };
    return _cachedPublicById;
  }

  Set<String> _resolveMemoizedVaultIdSet(VaultStore? vaultStore) {
    if (vaultStore == null) return const <String>{};
    if (identical(vaultStore, _cachedVaultStoreRef) &&
        _vaultRevision == _cachedVaultRev) {
      return _cachedVaultIdSet;
    }
    _cachedVaultStoreRef = vaultStore;
    _cachedVaultRev = _vaultRevision;
    _cachedVaultIdSet = <String>{
      for (final item in vaultStore.items) item.id,
    };
    return _cachedVaultIdSet;
  }

  ({
    List<BucketListItemDef> volumeVisibleItems,
    int completedTotal,
    int hiddenInVolumeCount,
    int hiddenInChapterCount,
    List<BucketListItemDef> filteredItems,
  })
  _resolveMemoizedBucketLists({
    required BucketListState state,
    required BucketVolume effectiveVolume,
    required BucketChapter? activeChapter,
  }) {
    if (identical(state, _cachedFilterStateRef) &&
        effectiveVolume == _cachedFilterVolume &&
        activeChapter == _cachedFilterChapter &&
        _statusFilter == _cachedFilterStatus &&
        _showHiddenItems == _cachedFilterShowHidden) {
      return (
        volumeVisibleItems: _cachedVolumeVisibleItems,
        completedTotal: _cachedCompletedTotal,
        hiddenInVolumeCount: _cachedHiddenInVolumeCount,
        hiddenInChapterCount: _cachedHiddenInChapterCount,
        filteredItems: _cachedFilteredItems,
      );
    }

    final volumeVisibleItems = LoveBucketCatalog.byVolume(
      effectiveVolume,
      state,
    );
    int completedTotal = 0;
    for (final item in volumeVisibleItems) {
      if (state.isCompleted(item.id)) {
        completedTotal += 1;
      }
    }
    final volumeAllIncludingHidden = LoveBucketCatalog.byVolume(
      effectiveVolume,
      state,
      includeHidden: true,
    );
    final int hiddenInVolumeCount = math.max(
      0,
      volumeAllIncludingHidden.length - volumeVisibleItems.length,
    );
    final chapterAllIncludingHidden = LoveBucketCatalog.byVolume(
      effectiveVolume,
      state,
      chapter: activeChapter,
      includeHidden: true,
    );
    final chapterItems = _showHiddenItems
        ? chapterAllIncludingHidden
        : LoveBucketCatalog.byVolume(
            effectiveVolume,
            state,
            chapter: activeChapter,
            includeHidden: false,
          );
    final int hiddenInChapterCount = _showHiddenItems
        ? 0
        : math.max(0, chapterAllIncludingHidden.length - chapterItems.length);
    final filteredItems = chapterItems.where((item) {
      final done = state.isCompleted(item.id);
      return switch (_statusFilter) {
        _BucketStatusFilter.all => true,
        _BucketStatusFilter.completed => done,
        _BucketStatusFilter.pending => !done,
      };
    }).toList(growable: false);

    _cachedFilterStateRef = state;
    _cachedFilterVolume = effectiveVolume;
    _cachedFilterChapter = activeChapter;
    _cachedFilterStatus = _statusFilter;
    _cachedFilterShowHidden = _showHiddenItems;
    _cachedVolumeVisibleItems = volumeVisibleItems;
    _cachedCompletedTotal = completedTotal;
    _cachedHiddenInVolumeCount = hiddenInVolumeCount;
    _cachedHiddenInChapterCount = hiddenInChapterCount;
    _cachedFilteredItems = filteredItems;

    return (
      volumeVisibleItems: volumeVisibleItems,
      completedTotal: completedTotal,
      hiddenInVolumeCount: hiddenInVolumeCount,
      hiddenInChapterCount: hiddenInChapterCount,
      filteredItems: filteredItems,
    );
  }

  ({
    _BucketPhotoVisualState state,
    LibraryPhotoEntry? entry,
  }) _resolvePhotoState(
    BucketCompletionRecord rec,
    Map<String, LibraryPhotoEntry> publicById,
    Set<String> vaultIdSet,
  ) {
    final pid = rec.photoId?.trim();
    final isVaultRecord =
        _isVaultLikePath(rec.photoPathSnapshot) ||
        _isVaultLikeAlbumId(rec.albumId) ||
        (pid != null && pid.isNotEmpty && vaultIdSet.contains(pid));
    if (isVaultRecord) {
      return (state: _BucketPhotoVisualState.vaultSealed, entry: null);
    }
    if (pid != null && pid.isNotEmpty) {
      final matched = publicById[pid];
      if (matched != null &&
          !_isVaultLikePath(matched.photo.assetPath) &&
          !_isVaultLikePath(matched.photo.motionVideoPath)) {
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

  static String _formatShortMonthDay(BucketCompletionRecord rec) {
    final String? dayKey = rec.effectiveDayKey;
    if (dayKey != null) {
      final parts = dayKey.split('-');
      if (parts.length == 3) {
        return '${parts[1]}.${parts[2]}';
      }
    }
    final int ms = rec.completedAtMs;
    if (ms > 0 && ms <= 4102444800000) {
      try {
        final dt = DateTime.fromMillisecondsSinceEpoch(ms);
        return '${dt.month.toString().padLeft(2, '0')}.${dt.day.toString().padLeft(2, '0')}';
      } catch (_) {}
    }
    return '已打卡';
  }

  static String _chapterShortTag(BucketChapter chapter) {
    return switch (chapter) {
      BucketChapter.seasons => '四季',
      BucketChapter.travel => '远行',
      BucketChapter.dining => '三餐',
      BucketChapter.midnight => '深夜',
      BucketChapter.milestones => '里程碑',
      BucketChapter.soulResonance => '同频',
      BucketChapter.sharedSkills => '挑战',
      BucketChapter.coCreationHome => '造家',
      BucketChapter.contrastRomance => '浪漫',
      BucketChapter.longTermVow => '盟约',
    };
  }

  static String _compactLabel(String raw, {int maxRunes = 4}) {
    String clean = raw.trim();
    if (clean.isEmpty) return '';
    for (final sep in const <String>['·', '•', '/', '-', ' ']) {
      if (clean.contains(sep)) {
        final segments = clean
            .split(sep)
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList(growable: false);
        if (segments.isNotEmpty) {
          clean = segments.last;
        }
      }
    }
    final Characters chars = clean.characters;
    if (chars.length <= maxRunes) return clean;
    return chars.take(maxRunes).toString();
  }

  void _toggleViewMode() {
    V3HapticsBridge.trigger('light_tap');
    _expandedMetadataItemId.value = null;
    setState(() {
      _useListView = !_useListView;
      _lastPreferredListView = _useListView;
    });
  }

  void _toggleExpandedMetadata(String itemId) {
    _expandedMetadataItemId.value =
        _expandedMetadataItemId.value == itemId ? null : itemId;
  }

  /// 统一解析双人配对态打卡/感言事实源（严守单人态 0 泄漏、消除伴侣已打卡未写感言时的状态撕裂）。
  ({bool myDualDone, bool partnerDone, bool hasAnyShared}) _resolveDualActivity(
    String itemId,
  ) {
    final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
    if (coupleStore == null || !coupleStore.isPaired) {
      return (myDualDone: false, partnerDone: false, hasAnyShared: false);
    }
    final dualRec = coupleStore.mergeEngine.bucketRecords[itemId];
    if (dualRec == null) {
      return (myDualDone: false, partnerDone: false, hasAnyShared: false);
    }
    final String myId = coupleStore.myMemberId;
    final String? partnerId = coupleStore.space.partner?.memberId;
    final BucketMemberNote? myNote = dualRec.notesByMember[myId];
    BucketMemberNote? partnerNote;
    if (partnerId != null && dualRec.notesByMember.containsKey(partnerId)) {
      partnerNote = dualRec.notesByMember[partnerId];
    } else {
      for (final entry in dualRec.notesByMember.entries) {
        if (entry.key != myId) {
          partnerNote = entry.value;
          break;
        }
      }
    }
    final bool myDualDone =
        dualRec.completedByMemberIds.contains(myId) ||
        (myNote != null && myNote.note.trim().isNotEmpty);
    final bool partnerDone =
        (partnerId != null &&
            dualRec.completedByMemberIds.contains(partnerId)) ||
        dualRec.completedByMemberIds.any((id) => id != myId) ||
        (partnerNote != null && partnerNote.note.trim().isNotEmpty);
    final bool hasAnyShared =
        dualRec.completedByMemberIds.isNotEmpty ||
        dualRec.notesByMember.isNotEmpty;
    return (
      myDualDone: myDualDone,
      partnerDone: partnerDone,
      hasAnyShared: hasAnyShared,
    );
  }

  void _handleBucketItemTap(
    BucketListItemDef item,
    BucketCompletionRecord? rec,
    ({_BucketPhotoVisualState state, LibraryPhotoEntry? entry}) resolved,
  ) {
    if (rec == null) {
      final dual = _resolveDualActivity(item.id);
      if (dual.hasAnyShared) {
        _openDualPerspectiveSheet(item, showLightUpCta: true);
      } else {
        _openLightUpFlow(item);
      }
    } else {
      _openCompletedDetailSheet(item, rec, resolved.state, resolved.entry);
    }
  }

  List<MetadataPillSpec> _buildListRowMetadataPills({
    required BucketListItemDef item,
    required BucketCompletionRecord? record,
    required BucketListState state,
    required LibraryPhotoEntry? photoEntry,
    required ({bool myDualDone, bool partnerDone, bool hasAnyShared})
    dualActivity,
  }) {
    // 标签 1：关联照片/打卡真实地点短名，缺省回退章节短名
    final String rawLocation =
        (record?.locationLabel ?? '').trim().isNotEmpty
        ? record!.locationLabel!.trim()
        : ((photoEntry?.photo.resolvedCity ?? '').trim().isNotEmpty
              ? photoEntry!.photo.resolvedCity!.trim()
              : (photoEntry?.photo.location ?? '').trim());
    final String shortPlace = _compactLabel(rawLocation, maxRunes: 4);
    final MetadataPillSpec tag1 = shortPlace.isNotEmpty
        ? MetadataPillSpec(
            label: shortPlace,
            icon: Icons.location_on_outlined,
          )
        : MetadataPillSpec(label: _chapterShortTag(item.chapter));

    // 标签 2：已完成显 MM.DD，有约定显 本周约/明日约，未完成显 待完成
    final MetadataPillSpec tag2;
    if (record != null) {
      tag2 = MetadataPillSpec(
        label: _formatShortMonthDay(record),
        icon: Icons.calendar_today_outlined,
      );
    } else if (state.weeklyPromiseItemId == item.id) {
      tag2 = const MetadataPillSpec(
        label: '本周约',
        icon: Icons.event_available_outlined,
      );
    } else if (state.tomorrowPromiseItemId == item.id) {
      tag2 = const MetadataPillSpec(
        label: '明日约',
        icon: Icons.event_available_outlined,
      );
    } else {
      tag2 = const MetadataPillSpec(label: '待完成');
    }

    // 标签 3：严守单/双人态隔离（单人态绝不虚构“双人”或假伴侣名）
    final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
    final bool isCouplePaired = coupleStore != null && coupleStore.isPaired;
    final MetadataPillSpec tag3;
    if (!isCouplePaired) {
      if (record != null && record.isLiveOnSite) {
        tag3 = const MetadataPillSpec(
          label: '现场',
          icon: Icons.auto_awesome_rounded,
          highlighted: true,
        );
      } else if (record != null) {
        tag3 = const MetadataPillSpec(label: '已点亮', highlighted: true);
      } else {
        tag3 = MetadataPillSpec(label: item.codeLabel);
      }
    } else {
      final bool myDone = record != null || dualActivity.myDualDone;
      final bool partnerDone = dualActivity.partnerDone;
      final String partnerName = _compactLabel(
        coupleStore.space.partner?.displayName ?? '',
        maxRunes: 3,
      );

      if (myDone && partnerDone) {
        tag3 = const MetadataPillSpec(label: '双方已打卡', highlighted: true);
      } else if (partnerDone) {
        tag3 = MetadataPillSpec(
          label: partnerName.isNotEmpty ? '$partnerName已打卡' : 'Ta已打卡',
          icon: Icons.person_outline_rounded,
          highlighted: true,
        );
      } else if (myDone) {
        tag3 = const MetadataPillSpec(
          label: '等Ta补记',
          icon: Icons.people_outline_rounded,
          highlighted: true,
        );
      } else {
        tag3 = const MetadataPillSpec(
          label: '待共赴',
          icon: Icons.people_outline_rounded,
        );
      }
    }

    return <MetadataPillSpec>[tag1, tag2, tag3];
  }

  Widget _buildViewModeToggleButton({
    required AdaptivePhotoTheme theme,
    required bool compact,
    required bool iconOnly,
    bool fullWidth = false,
  }) {
    final String semanticLabel = _useListView
        ? '当前为清单视图，轻点切换画廊视图'
        : '当前为画廊视图，轻点切换清单视图';

    Widget buildSegment({
      required bool active,
      required IconData icon,
      required String label,
    }) {
      return Container(
        padding: EdgeInsets.symmetric(
          horizontal: iconOnly ? 7.0 : (fullWidth ? 10.0 : 8.0),
          vertical: fullWidth ? 7.5 : 4.5,
        ),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: active ? theme.paperFrameBg : Colors.transparent,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Icon(
              icon,
              size: iconOnly ? 14.5 : 13.5,
              color: active ? theme.accent : theme.textSecondary,
            ),
            if (!iconOnly) ...<Widget>[
              const SizedBox(width: 3.5),
              Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: ThemeTypography.metaStyle(
                  color: active ? theme.textPrimary : theme.textSecondary,
                  fontSize: compact ? 10.8 : 11.4,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ],
        ),
      );
    }

    return Semantics(
      button: true,
      excludeSemantics: true,
      label: semanticLabel,
      child: SpringPressable(
        key: const Key('bucket_view_mode_toggle_btn'),
        onTap: _toggleViewMode,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: Container(
          constraints: const BoxConstraints(minWidth: 44.0, minHeight: 44.0),
          alignment: Alignment.center,
          color: Colors.transparent,
          child: Container(
            padding: const EdgeInsets.all(2.5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: theme.surfaceSecondary,
              border: Border.all(
                color: theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
            ),
            child: Row(
              mainAxisSize: fullWidth ? MainAxisSize.max : MainAxisSize.min,
              children: <Widget>[
                if (fullWidth)
                  Expanded(
                    child: buildSegment(
                      active: !_useListView,
                      icon: Icons.grid_view_rounded,
                      label: '画廊',
                    ),
                  )
                else
                  buildSegment(
                    active: !_useListView,
                    icon: Icons.grid_view_rounded,
                    label: '画廊',
                  ),
                if (fullWidth)
                  Expanded(
                    child: buildSegment(
                      active: _useListView,
                      icon: Icons.view_agenda_outlined,
                      label: '清单',
                    ),
                  )
                else
                  buildSegment(
                    active: _useListView,
                    icon: Icons.view_agenda_outlined,
                    label: '清单',
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  bool _isWeeklyPromiseToday(BucketListState state, String itemId) {
    if (state.weeklyPromiseItemId != itemId) return false;
    final todayKey = RitualsStore.dayKeyOf(_now);
    return state.weeklyPromiseDayKey == todayKey;
  }

  Future<void> _showDailyLimitNoticeCard(BucketListItemDef targetItem) async {
    if (_modalSheetOpen || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    V3HapticsBridge.trigger('light_tap');
    final now = _now;
    final todayId = widget.ritualsStore.todayCompletedItemId(now);
    final todayItem = todayId == null
        ? null
        : LoveBucketCatalog.findItem(widget.ritualsStore.bucketList, todayId);
    final remaining = widget.ritualsStore.remainingDurationUntilTomorrow(now);
    final countdown = _formatCountdownHhMm(remaining);
    final theme = _liveTheme;

    _modalSheetOpen = true;
    String? action;
    try {
      action = await showDialog<String>(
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
                Icon(
                  Icons.hourglass_bottom_rounded,
                  size: 18,
                  color: theme.accent,
                ),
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
            content: SingleChildScrollView(
              child: Column(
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
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => _safePopRoute(dCtx, 'dismiss'),
                child: Text(
                  '好，明天见',
                  style: TextStyle(color: theme.textSecondary),
                ),
              ),
              TextButton(
                key: const Key('bucket_set_tomorrow_promise_btn'),
                onPressed: () => _safePopRoute(dCtx, 'promise'),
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
    } finally {
      _modalSheetOpen = false;
    }

    if (!mounted || action != 'promise') return;
    await widget.ritualsStore.setTomorrowPromise(targetItem.id);
    if (!mounted) return;
    GlassToast.show(
      context,
      '已将《${targetItem.title}》设为明日约定',
      theme: _liveTheme,
      icon: Icons.event_available_outlined,
    );
  }

  Future<void> _openLightUpFlow(
    BucketListItemDef item, {
    BucketCompletionRecord? existing,
    LibraryPhotoEntry? prefillEntry,
    String? prefillNote,
    bool isLiveCaptured = false,
  }) async {
    if (_modalSheetOpen || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final now = _now;
    if (existing == null && !widget.ritualsStore.canCompleteToday(item.id, now)) {
      await _showDailyLimitNoticeCard(item);
      return;
    }

    final state = widget.ritualsStore.bucketList;
    final isWeeklyToday = _isWeeklyPromiseToday(state, item.id);
    final beforeVol1Done = widget.ritualsStore.isVolume1Completed;

    _modalSheetOpen = true;
    BucketPhotoSelection? selection;
    try {
      selection = await showBucketPhotoPickerSheet(
        context,
        theme: _liveTheme,
        libraryStore: widget.libraryStore,
        ritualsStore: widget.ritualsStore,
        item: item,
        initialNote: prefillNote ?? existing?.note ?? '',
        initialPhotoId: prefillEntry?.photo.id ?? existing?.photoId,
        initialLocation: prefillEntry?.photo.location ?? existing?.locationLabel,
        isWeeklyPromiseToday: isWeeklyToday,
        isLiveCaptured: isLiveCaptured,
        visionService: _vision,
      );
    } finally {
      _modalSheetOpen = false;
    }
    if (!mounted || selection == null) return;

    if (selection.openTimeFrameCamera) {
      final beforeIds = widget.libraryStore
          .allPhotoEntries()
          .map((e) => e.photo.id)
          .toSet();
      final albumId = widget.libraryStore.albums.firstOrNull?.albumId;
      await openTimeFrameCameraPage(
        context,
        theme: _liveTheme,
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
          existing: existing,
          prefillEntry: newlyCaptured,
          prefillNote: selection.note,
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
    final coupleStore = widget.coupleSpaceStore;
    bool coupleSyncFailed = false;
    if (coupleStore != null && coupleStore.isPaired) {
      try {
        await coupleStore.upsertBucketPerspective(
          bucketItemId: item.id,
          note: selection.note.trim(),
          completed: true,
          linkedPhotoId: selection.entry?.photo.id ?? '',
        );
      } catch (_) {
        coupleSyncFailed = true;
      }
    }
    if (!mounted) return;

    GlassToast.show(
      context,
      coupleSyncFailed
          ? '已本地点亮「${item.title}」，双人视角待网络恢复后同步'
          : (existing == null
                ? '已盖章点亮「${item.title}」'
                : '已更新「${item.title}」票根'),
      theme: _liveTheme,
      icon: coupleSyncFailed
          ? Icons.cloud_off_rounded
          : Icons.auto_awesome_rounded,
    );

    if (!beforeVol1Done &&
        widget.ritualsStore.isVolume1Completed &&
        !widget.ritualsStore.isVolume2Unlocked) {
      _didAutoPromptCeremony = true;
      await _showVolume2UnlockCeremonyOverlay();
    }
  }

  void _enterVolume2AfterUnlock({bool showBonusHint = false}) {
    if (!mounted) return;
    setState(() {
      _selectedVolume = BucketVolume.volume2;
      _selectedChapter = null;
      _statusFilter = _BucketStatusFilter.all;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final reduceMotion = AppMotion.reduceMotionOf(context);
      if (reduceMotion) {
        _scrollController.jumpTo(0);
      } else {
        unawaited(
          _scrollController.animateTo(
            0,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
          ),
        );
      }
    });
    GlassToast.show(
      context,
      showBonusHint
          ? '第二卷《深海与共鸣》已翻开 · 赠今日新卷首件点亮礼遇'
          : '第二卷《深海与共鸣》已为你翻开',
      theme: _liveTheme,
      icon: Icons.auto_awesome_rounded,
    );
  }

  /// 满 100/100 电影级「隐藏卷启封」全屏火漆仪式弹层：
  /// - 启封前零剧透卷名，仅呈「第一卷 · 初见与烟火 · 100/100 圆满」与神秘火漆新卷册；
  /// - 点击或长按火漆破蜡 → 裂纹蔓延与星尘迸散 → 首次揭晓《第二卷 · 深海与共鸣（NO.101–NO.200）》并解锁；
  /// - 点「翻开第二卷」丝滑跳入第二卷并重置筛选滚回顶部，点「稍后再看」绝不死锁。
  Future<void> _showVolume2UnlockCeremonyOverlay() async {
    if (!widget.ritualsStore.isVolume1Completed || _ceremonyOpen) return;
    _ceremonyOpen = true;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    try {
      final openVol2Now = await showGeneralDialog<bool>(
        context: context,
        barrierDismissible: true,
        barrierLabel: '隐藏篇章启封仪式',
        barrierColor: const Color(0xA6161412),
        transitionDuration: Duration(milliseconds: reduceMotion ? 150 : 300),
        pageBuilder: (dialogCtx, _, _) {
          return _Volume2HiddenCeremonyOverlay(
            theme: _liveTheme,
            onCommitUnlock: () => widget.ritualsStore.unlockVolume2(now: _now),
          );
        },
        transitionBuilder: (ctx, animation, _, child) {
          return FadeTransition(
            opacity: animation.drive(CurveTween(curve: Curves.easeOutCubic)),
            child: child,
          );
        },
      );
      if (!mounted) return;
      if (openVol2Now == true) {
        if (!widget.ritualsStore.isVolume2Unlocked) {
          await widget.ritualsStore.unlockVolume2(now: _now);
        }
        if (mounted && widget.ritualsStore.isVolume2Unlocked) {
          _enterVolume2AfterUnlock(
            showBonusHint: widget.ritualsStore.hasActiveVolume2UnlockBonus(_now),
          );
        }
      }
    } finally {
      _ceremonyOpen = false;
    }
  }

  /// 内测体验版专属快捷面板（严格由 `kWithYouTestLabEnabled` 编译期常量门控，正式版零痕迹）。
  Future<void> _openBucketTestLabSheet() async {
    if (!kWithYouTestLabEnabled || _modalSheetOpen || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    V3HapticsBridge.trigger('light_tap');
    final theme = _liveTheme;
    _modalSheetOpen = true;
    String? action;
    try {
      action = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      sheetKey: const Key('bucket_test_lab_sheet'),
      maxHeightFactor: 0.75,
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      builder: (sheetCtx) {
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(Icons.science_outlined, size: 18, color: theme.accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '恋爱百事志 · 内测体验工具',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: theme.textPrimary,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ListTile(
                key: const Key('bucket_test_reset_today_btn'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.lock_open_rounded, color: theme.accent),
                title: Text(
                  '解除今日限 1 件（立即再测）',
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 14,
                  ),
                ),
                onTap: () => _safePopRoute(sheetCtx, 'reset_today'),
              ),
              ListTile(
                key: const Key('bucket_test_prefill_99_btn'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  Icons.playlist_add_check_rounded,
                  color: theme.accent,
                ),
                title: Text(
                  '一键填至 99/100（亲手盖章第 100 件触发第二卷破蜡启封）',
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 14,
                  ),
                ),
                onTap: () => _safePopRoute(sheetCtx, 'prefill_99'),
              ),
              ListTile(
                key: const Key('bucket_test_preview_ceremony_btn'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.auto_awesome_rounded, color: theme.accent),
                title: Text(
                  '直接预演满百火漆启封仪式',
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 14,
                  ),
                ),
                onTap: () => _safePopRoute(sheetCtx, 'preview_ceremony'),
              ),
              ListTile(
                key: const Key('bucket_test_reset_all_btn'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  Icons.restart_alt_rounded,
                  color: theme.dangerColor,
                ),
                title: Text(
                  '清空测试进度',
                  style: ThemeTypography.bodyStyle(
                    color: theme.dangerColor,
                    fontSize: 14,
                  ),
                ),
                onTap: () => _safePopRoute(sheetCtx, 'reset_all'),
              ),
            ],
          ),
        );
      },
    );
    } finally {
      _modalSheetOpen = false;
    }
    if (!mounted || action == null) return;
    switch (action) {
      case 'reset_today':
        await widget.ritualsStore.debugResetTodayBucketLimit(_now);
        if (mounted) {
          GlassToast.show(
            context,
            '已解除今日限 1 件，现在可立即再点亮 1 件',
            theme: theme,
            icon: Icons.check_circle_outline_rounded,
          );
        }
      case 'prefill_99':
        await widget.ritualsStore.debugPrefillVolume1To99(widget.libraryStore);
        if (mounted) {
          setState(() {
            _selectedVolume = BucketVolume.volume1;
            _selectedChapter = null;
            _statusFilter = _BucketStatusFilter.pending;
            _didAutoPromptCeremony = false;
          });
          GlassToast.show(
            context,
            '已填至 99/100 并筛出 NO.100，亲手盖章体验满百破蜡启封吧！',
            theme: theme,
            icon: Icons.auto_awesome_rounded,
          );
        }
      case 'preview_ceremony':
        await _previewVolume2CeremonyForTestLab();
      case 'reset_all':
        await widget.ritualsStore.debugResetBucketTestProgress();
        if (mounted) {
          setState(() {
            _selectedVolume = BucketVolume.volume1;
            _selectedChapter = null;
            _statusFilter = _BucketStatusFilter.all;
            _didAutoPromptCeremony = false;
          });
          GlassToast.show(
            context,
            '已清空百事志测试进度',
            theme: theme,
            icon: Icons.info_outline_rounded,
          );
        }
    }
  }

  Future<void> _previewVolume2CeremonyForTestLab() async {
    if (!kWithYouTestLabEnabled || _ceremonyOpen) return;
    _ceremonyOpen = true;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    try {
      final openVol2Now = await showGeneralDialog<bool>(
        context: context,
        barrierDismissible: true,
        barrierLabel: '隐藏篇章启封仪式预览',
        barrierColor: const Color(0xA6161412),
        transitionDuration: Duration(milliseconds: reduceMotion ? 150 : 300),
        pageBuilder: (dialogCtx, _, _) {
          return _Volume2HiddenCeremonyOverlay(
            theme: _liveTheme,
            onCommitUnlock: () async {
              if (widget.ritualsStore.isVolume1Completed) {
                return widget.ritualsStore.unlockVolume2(now: _now);
              }
              return widget.ritualsStore.debugUnlockVolume2ForTestLab(_now);
            },
          );
        },
        transitionBuilder: (ctx, animation, _, child) {
          return FadeTransition(
            opacity: animation.drive(CurveTween(curve: Curves.easeOutCubic)),
            child: child,
          );
        },
      );
      if (!mounted) return;
      if (openVol2Now == true) {
        if (!widget.ritualsStore.isVolume2Unlocked) {
          await widget.ritualsStore.debugUnlockVolume2ForTestLab(_now);
        }
        if (mounted && widget.ritualsStore.isVolume2Unlocked) {
          _enterVolume2AfterUnlock(
            showBonusHint: widget.ritualsStore.hasActiveVolume2UnlockBonus(_now),
          );
        }
      }
    } finally {
      _ceremonyOpen = false;
    }
  }

  Future<void> _syncDualPerspectiveToRituals(
    BucketListItemDef item,
    String note, {
    BucketCompletionRecord? existing,
  }) async {
    final latest =
        widget.ritualsStore.bucketList.completionOf(item.id) ?? existing;
    if (latest != null) {
      try {
        await widget.ritualsStore.completeBucketItem(
          itemId: item.id,
          photoId: latest.photoId,
          albumId: latest.albumId,
          photoPathSnapshot: latest.photoPathSnapshot,
          note: note,
          completedAtMs: latest.completedAtMs,
          completedDayKey: latest.effectiveDayKey,
          isLiveOnSite: latest.isLiveOnSite,
          locationLabel: latest.locationLabel,
          now: _now,
        );
      } catch (_) {
        if (mounted) {
          GlassToast.show(
            context,
            '双人感言已记录，本地票根同步稍后重试',
            theme: _liveTheme,
            icon: Icons.cloud_off_rounded,
          );
        }
      }
      return;
    }
    final now = _now;
    if (widget.ritualsStore.canCompleteToday(item.id, now)) {
      final beforeVol1Done = widget.ritualsStore.isVolume1Completed;
      try {
        await widget.ritualsStore.completeBucketItem(
          itemId: item.id,
          note: note,
          completedDayKey: RitualsStore.dayKeyOf(now),
          now: now,
        );
      } catch (_) {
        if (mounted) {
          GlassToast.show(
            context,
            '已保存双人感言，本地点亮同步暂未完成，请稍后重试',
            theme: _liveTheme,
            icon: Icons.cloud_off_rounded,
          );
        }
        return;
      }
      if (!mounted) return;
      GlassToast.show(
        context,
        '已同步双人感言并完成今日点亮（每日限 1 件）',
        theme: _liveTheme,
        icon: Icons.auto_awesome_rounded,
      );
      if (!beforeVol1Done &&
          widget.ritualsStore.isVolume1Completed &&
          !widget.ritualsStore.isVolume2Unlocked &&
          !_ceremonyOpen) {
        _didAutoPromptCeremony = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_ceremonyOpen) {
            unawaited(_showVolume2UnlockCeremonyOverlay());
          }
        });
      }
    } else if (mounted) {
      final rem = _formatCountdownHhMm(
        widget.ritualsStore.remainingDurationUntilTomorrow(now),
      );
      GlassToast.show(
        context,
        '已保存双人感言 · 今日 1 件点亮名额已用完，距明日可正式点亮还剩 $rem',
        theme: _liveTheme,
        icon: Icons.hourglass_bottom_rounded,
      );
    }
  }

  Future<void> _openDualPerspectiveSheet(
    BucketListItemDef item, {
    bool showLightUpCta = false,
  }) async {
    if (_modalSheetOpen || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final coupleStore = widget.coupleSpaceStore;
    if (coupleStore == null || !coupleStore.isPaired) return;
    V3HapticsBridge.trigger('light_tap');
    final theme = _liveTheme;
    _modalSheetOpen = true;
    String? action;
    try {
      action = await showGalleryModalSheet<String>(
        context: context,
        theme: theme,
        sheetKey: const Key('bucket_dual_perspective_sheet'),
        maxHeightFactor: 0.78,
        contentPadding: const EdgeInsets.fromLTRB(18, 4, 18, 16),
        builder: (sheetCtx) {
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                BucketDualPerspectiveCard(
                  key: const Key('bucket_dual_perspective_card'),
                  store: coupleStore,
                  theme: theme,
                  bucketItemId: item.id,
                  itemNumber: item.number,
                  title: item.title,
                  onPerspectiveSaved: (note) =>
                      _syncDualPerspectiveToRituals(item, note),
                ),
                if (showLightUpCta) ...<Widget>[
                  const SizedBox(height: 14),
                  Semantics(
                    button: true,
                    label: '选照片正式点亮这件小事',
                    child: SpringPressable(
                      key: const Key('bucket_dual_go_light_up_btn'),
                      onTap: () => _safePopRoute(sheetCtx, 'light_up'),
                      borderRadius: 14,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 44),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 11,
                        ),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: theme.controlActiveBg,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Text(
                          '选照片正式点亮这件小事',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.bodyStyle(
                            color: theme.controlActiveFg,
                            fontSize: 13.8,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      );
    } finally {
      _modalSheetOpen = false;
    }
    if (!mounted) return;
    if (action == 'light_up') {
      final latestRec = widget.ritualsStore.bucketList.completionOf(item.id);
      await _openLightUpFlow(item, existing: latestRec);
    }
  }

  Future<void> _openCompletedDetailSheet(
    BucketListItemDef item,
    BucketCompletionRecord rec,
    _BucketPhotoVisualState photoState,
    LibraryPhotoEntry? entry,
  ) async {
    if (_modalSheetOpen || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    V3HapticsBridge.trigger('light_tap');
    final theme = _liveTheme;
    final isTodayItem = widget.ritualsStore.isCompletedToday(item.id, _now);
    final Listenable detailListenable = Listenable.merge(<Listenable>[
      widget.ritualsStore,
      ?widget.coupleSpaceStore,
    ]);

    _modalSheetOpen = true;
    String? action;
    try {
      action = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      sheetKey: const Key('bucket_item_detail_sheet'),
      maxHeightFactor: 0.80,
      contentPadding: const EdgeInsets.fromLTRB(18, 4, 18, 14),
      builder: (sheetCtx) {
        return AnimatedBuilder(
          animation: detailListenable,
          builder: (context, _) {
            final liveRec =
                widget.ritualsStore.bucketList.completionOf(item.id) ?? rec;
            return SingleChildScrollView(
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
                              '点亮于 ${_formatCompletedDate(liveRec.completedAtMs)}',
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: 11.8,
                              ).copyWith(
                                fontFeatures: ThemeTypography.tabularFigures,
                              ),
                            ),
                            if (liveRec.locationLabel != null &&
                                liveRec.locationLabel!.isNotEmpty)
                              Text(
                                '· ${liveRec.locationLabel}',
                                style: ThemeTypography.metaStyle(
                                  color: theme.textSecondary,
                                  fontSize: 11.8,
                                ),
                              ),
                            if (liveRec.isLiveOnSite)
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
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Icon(
                                      Icons.auto_awesome_rounded,
                                      size: 11,
                                      color: theme.isLight
                                          ? const Color(0xFF946616)
                                          : const Color(0xFFF3CF88),
                                    ),
                                    const SizedBox(width: 3),
                                    Text(
                                      '现场打卡',
                                      style: ThemeTypography.metaStyle(
                                        color: theme.isLight
                                            ? const Color(0xFF946616)
                                            : const Color(0xFFF3CF88),
                                        fontSize: 10.4,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                        if (widget.coupleSpaceStore != null &&
                            widget.coupleSpaceStore!.isPaired) ...<Widget>[
                          const SizedBox(height: 12),
                          BucketDualPerspectiveCard(
                            key: const Key('bucket_dual_perspective_card'),
                            store: widget.coupleSpaceStore!,
                            theme: theme,
                            bucketItemId: item.id,
                            itemNumber: item.number,
                            title: item.title,
                            onPerspectiveSaved: (note) =>
                                _syncDualPerspectiveToRituals(
                                  item,
                                  note,
                                  existing: liveRec,
                                ),
                          ),
                        ],
                        if (liveRec.note.trim().isNotEmpty) ...<Widget>[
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
                              liveRec.note.trim(),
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
                            onTap: () => _safePopRoute(sheetCtx, 'view'),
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
                          onTap: () => _safePopRoute(sheetCtx, 'edit'),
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
                          onTap: () => _safePopRoute(sheetCtx, 'uncomplete'),
                        ),
                      ],
                    ),
            );
          },
        );
      },
    );
    } finally {
      _modalSheetOpen = false;
    }

    if (!mounted || action == null) return;
    final latestRec = widget.ritualsStore.bucketList.completionOf(item.id);
    if (action == 'view') {
      if (latestRec == null) {
        GlassToast.show(
          context,
          '该打卡记录已撤销或更新',
          theme: _liveTheme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      final latestResolved = _resolvePhotoState(
        latestRec,
        _resolveMemoizedPublicById(),
        _resolveMemoizedVaultIdSet(_boundVaultStore),
      );
      if (latestResolved.state != _BucketPhotoVisualState.publicPhoto ||
          latestResolved.entry == null) {
        GlassToast.show(
          context,
          latestResolved.state == _BucketPhotoVisualState.vaultSealed
              ? '该照片已移入私密暗室，请在暗室中查看'
              : '关联照片已删除或不可查看',
          theme: _liveTheme,
          icon: Icons.photo_outlined,
        );
        return;
      }
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          builder: (_) => PhotoViewerPage(
            entries: <LibraryPhotoEntry>[latestResolved.entry!],
            initialIndex: 0,
            interactionStore: widget.interactionStore,
            libraryStore: widget.libraryStore,
            thumbnailProviders: const <String, ImageProvider>{},
            ritualsStore: widget.ritualsStore,
            coupleSpaceStore: widget.coupleSpaceStore,
          ),
        ),
      );
    } else if (action == 'edit') {
      await _openLightUpFlow(item, existing: latestRec ?? rec);
    } else if (action == 'uncomplete') {
      await widget.ritualsStore.uncompleteBucketItem(item.id);
      final coupleStore = widget.coupleSpaceStore;
      bool coupleSyncFailed = false;
      if (coupleStore != null && coupleStore.isPaired) {
        try {
          await coupleStore.upsertBucketPerspective(
            bucketItemId: item.id,
            note: '',
            completed: false,
            linkedPhotoId: '',
          );
        } catch (_) {
          coupleSyncFailed = true;
        }
      }
      if (mounted) {
        GlassToast.show(
          context,
          coupleSyncFailed
              ? '已本地撤销点亮，双人视角待网络恢复后同步'
              : (isTodayItem
                    ? '已撤销今日点亮，今日打卡名额已释放'
                    : '已取消点亮「${item.title}」'),
          theme: _liveTheme,
          icon: coupleSyncFailed
              ? Icons.cloud_off_rounded
              : Icons.info_outline_rounded,
        );
      }
    }
  }

  Future<void> _openInspirationDrawDialog() async {
    if (_modalSheetOpen || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    V3HapticsBridge.trigger('light_tap');
    final state = widget.ritualsStore.bucketList;
    List<BucketListItemDef> pending = _selectedVolume == BucketVolume.volume2 &&
            state.volume2Unlocked
        ? LoveBucketCatalog.byVolume(BucketVolume.volume2, state)
              .where((item) => !state.isCompleted(item.id))
              .toList(growable: false)
        : const <BucketListItemDef>[];
    if (pending.isEmpty) {
      pending = LoveBucketCatalog.mergedItems(state)
          .where((item) => !state.isCompleted(item.id))
          .toList(growable: false);
    }
    if (pending.isEmpty) {
      GlassToast.show(
        context,
        '当前清单已全部点亮！可以前往「我们的续篇」续写专属小事',
        theme: _liveTheme,
        icon: Icons.auto_awesome_rounded,
      );
      return;
    }

    var picked = pending[_random.nextInt(pending.length)];
    _modalSheetOpen = true;
    ({String action, BucketListItemDef item})? result;
    try {
      result = await showDialog<({String action, BucketListItemDef item})>(
        context: context,
        builder: (dCtx) {
          final theme = _liveTheme;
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
                content: SingleChildScrollView(
                  child: Column(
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
                          ).copyWith(
                            fontFeatures: ThemeTypography.tabularFigures,
                          ),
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
                        '设为「本周约定」并在约定当天现拍点亮，可额外点亮「现场打卡」金色徽章',
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary.withValues(alpha: 0.8),
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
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
                            final cand =
                                pending[_random.nextInt(pending.length)];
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
                    onPressed: () => _safePopRoute(dCtx, (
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
                    onPressed: () => _safePopRoute(dCtx, (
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
    } finally {
      _modalSheetOpen = false;
    }

    if (!mounted || result == null) return;
    if (result.action == 'weekly') {
      await widget.ritualsStore.setWeeklyPromise(
        result.item.id,
        dayKey: RitualsStore.dayKeyOf(_now),
      );
      if (!mounted) return;
      GlassToast.show(
        context,
        '已将《${result.item.title}》设为本周约定，今日现拍点亮可获「现场打卡」金色徽章',
        theme: _liveTheme,
        icon: Icons.auto_awesome_rounded,
      );
    } else if (result.action == 'light') {
      await _openLightUpFlow(result.item);
    }
  }

  Future<void> _openCustomItemEditor({CustomBucketItem? editing}) async {
    if (_modalSheetOpen || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    V3HapticsBridge.trigger('light_tap');
    _modalSheetOpen = true;
    ({String title, String subtitle, BucketChapter chapter})? result;
    try {
      result = await showDialog<
        ({String title, String subtitle, BucketChapter chapter})
      >(
        context: context,
        builder: (dCtx) => _CustomBucketItemDialog(
          theme: _liveTheme,
          editing: editing,
        ),
      );
    } finally {
      _modalSheetOpen = false;
    }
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
          '已新增至「我们的续篇」',
          theme: _liveTheme,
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
          theme: _liveTheme,
          icon: Icons.check_circle_outline_rounded,
        );
      }
    }
  }

  Future<void> _openItemOptionsSheet(BucketListItemDef item) async {
    if (_modalSheetOpen || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    V3HapticsBridge.trigger('light_tap');
    final theme = _liveTheme;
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

    _modalSheetOpen = true;
    String? action;
    try {
      action = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      maxHeightFactor: 0.65,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      builder: (sheetCtx) {
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (widget.coupleSpaceStore != null &&
                  widget.coupleSpaceStore!.isPaired)
                ListTile(
                  key: const Key('bucket_opt_dual_perspective'),
                  leading: Icon(
                    Icons.auto_stories_outlined,
                    color: theme.accent,
                  ),
                  title: Text(
                    '查看 / 编辑双视角感言',
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 14.5,
                    ),
                  ),
                  onTap: () => _safePopRoute(sheetCtx, 'dual_perspective'),
                ),
              if (!state.isCompleted(item.id))
                ListTile(
                  key: const Key('bucket_opt_set_tomorrow'),
                  leading: Icon(
                    Icons.event_available_outlined,
                    color: theme.accent,
                  ),
                  title: Text(
                    '设为明日约定',
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 14.5,
                    ),
                  ),
                  onTap: () => _safePopRoute(sheetCtx, 'tomorrow'),
                ),
              if (customMatch != null) ...<Widget>[
                ListTile(
                  key: const Key('bucket_opt_edit_custom'),
                  leading: Icon(Icons.edit_outlined, color: theme.accent),
                  title: Text(
                    '编辑自定义小事',
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 14.5,
                    ),
                  ),
                  onTap: () => _safePopRoute(sheetCtx, 'edit_custom'),
                ),
                ListTile(
                  key: const Key('bucket_opt_delete_custom'),
                  leading: Icon(
                    Icons.delete_outline_rounded,
                    color: theme.dangerColor,
                  ),
                  title: Text(
                    '删除自定义小事',
                    style: ThemeTypography.bodyStyle(
                      color: theme.dangerColor,
                      fontSize: 14.5,
                    ),
                  ),
                  onTap: () => _safePopRoute(sheetCtx, 'delete_custom'),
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
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 14.5,
                    ),
                  ),
                  onTap: () => _safePopRoute(sheetCtx, 'toggle_hide'),
                ),
            ],
          ),
        );
      },
    );
    } finally {
      _modalSheetOpen = false;
    }

    if (!mounted || action == null) return;
    if (action == 'dual_perspective') {
      await _openDualPerspectiveSheet(
        item,
        showLightUpCta: !state.isCompleted(item.id),
      );
    } else if (action == 'tomorrow') {
      await widget.ritualsStore.setTomorrowPromise(item.id);
      if (mounted) {
        GlassToast.show(
          context,
          '已将《${item.title}》设为明日约定',
          theme: _liveTheme,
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
          theme: _liveTheme,
          icon: Icons.delete_outline_rounded,
        );
      }
    } else if (action == 'toggle_hide') {
      await widget.ritualsStore.toggleHideBucketItem(item.id);
      if (mounted) {
        GlassToast.show(
          context,
          isHidden ? '已恢复显示「${item.title}」' : '已隐藏「${item.title}」',
          theme: _liveTheme,
          icon: Icons.check_circle_outline_rounded,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final vaultStore = _boundVaultStore;

    return AnimatedBuilder(
      animation: _mergedListenable,
      builder: (context, _) {
        final theme = _liveTheme;
        final windowSpec = AppWindowSpec.of(context);
        final mediaSize = MediaQuery.sizeOf(context);
        final mediaPad = MediaQuery.paddingOf(context);
        final screenWidth = mediaSize.width;
        final screenHeight = mediaSize.height;
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final textScale = MediaQuery.textScalerOf(context).scale(1.0);
        final bool isTabletLandscape = windowSpec.useLeftNavRail;
        final bool isTabletPortrait =
            windowSpec.isTabletDevice && !isTabletLandscape;
        final double hPad = windowSpec.horizontalPadding;
        final double safeScreenWidth = math.max(
          240.0,
          screenWidth - mediaPad.horizontal,
        );
        final bool compact = safeScreenWidth <= 345;
        final bool compactToolbar =
            safeScreenWidth < 400.0 ||
            textScale > 1.15 ||
            (kWithYouTestLabEnabled && safeScreenWidth < 460.0);
        final double leftRailOuterWidth = 268.0 + hPad + 8.0;
        final double effectiveGridAreaWidth = isTabletLandscape
            ? math.max(
                320.0,
                safeScreenWidth - leftRailOuterWidth - 8.0 - hPad,
              )
            : (isTabletPortrait
                ? math.min(safeScreenWidth, 760.0) - hPad * 2
                : safeScreenWidth - hPad * 2);
        final double availH = math.max(
          200.0,
          screenHeight -
              mediaPad.top -
              mediaPad.bottom -
              (isTabletLandscape ? 64.0 : 108.0),
        );
        final int gridColumns = isTabletLandscape
            ? windowSpec.gridColumnsForWidth(
                effectiveGridAreaWidth,
                targetTileWidth: 220.0,
                minCols: 2,
                maxCols: 4,
              )
            : (windowSpec.isPhoneLandscape
                ? windowSpec.gridColumnsForWidth(
                    effectiveGridAreaWidth,
                    targetTileWidth: 210.0,
                    minCols: 2,
                    maxCols: 4,
                  )
                : (isTabletPortrait ? 3 : 2));
        final double tileWidth =
            ((effectiveGridAreaWidth - (gridColumns - 1) * 10.0) / gridColumns)
                .clamp(120.0, 280.0);
        final double clampedScale = textScale.clamp(1.0, 1.35);
        final double rawGridExtent = math.max(
          196.0,
          tileWidth / (compact ? 0.72 : 0.78) + (clampedScale - 1.0) * 34.0,
        );
        final double maxCompactExtent = math.max(190.0, availH * 0.72);
        final double gridMainAxisExtent = windowSpec.isCompactHeight
            ? math.min(rawGridExtent, maxCompactExtent)
            : rawGridExtent;
        final state = widget.ritualsStore.bucketList;
        final now = _now;
        final todayDoneId = widget.ritualsStore.todayCompletedItemId(now);
        final vol1DoneCount = widget.ritualsStore.volume1CompletedCount;
        final vol1Full = widget.ritualsStore.isVolume1Completed;
        final vol2Unlocked = widget.ritualsStore.isVolume2Unlocked;

        // 零剧透档位 A：未解锁前顶栏严格仅渲染 2 段（恋爱百事 / 我们的续篇）；解锁后自然舒展为 3 段（无锁头）
        final visibleVolumes = vol2Unlocked
            ? const <BucketVolume>[
                BucketVolume.volume1,
                BucketVolume.volume2,
                BucketVolume.volume3,
              ]
            : const <BucketVolume>[
                BucketVolume.volume1,
                BucketVolume.volume3,
              ];
        final effectiveVolume =
            (!vol2Unlocked && _selectedVolume == BucketVolume.volume2)
            ? BucketVolume.volume1
            : _selectedVolume;

        final publicById = _resolveMemoizedPublicById();
        final vaultIdSet = _resolveMemoizedVaultIdSet(vaultStore);

        final volumeChapters = BucketChapter.chaptersFor(effectiveVolume);
        final activeChapter =
            _selectedChapter != null && volumeChapters.contains(_selectedChapter)
            ? _selectedChapter
            : null;

        final memoizedLists = _resolveMemoizedBucketLists(
          state: state,
          effectiveVolume: effectiveVolume,
          activeChapter: activeChapter,
        );
        final volumeVisibleItems = memoizedLists.volumeVisibleItems;
        final totalCount = volumeVisibleItems.length;
        final completedTotal = memoizedLists.completedTotal;
        final hiddenInVolumeCount = memoizedLists.hiddenInVolumeCount;
        final hiddenInChapterCount = memoizedLists.hiddenInChapterCount;
        final progressRatio = totalCount <= 0
            ? 0.0
            : (completedTotal / totalCount).clamp(0.0, 1.0);
        final filteredItems = memoizedLists.filteredItems;
        final bool isVolume3TrulyEmpty =
            effectiveVolume == BucketVolume.volume3 &&
            state.customItems.isEmpty;
        final bool hiddenBlockingEmpty =
            !isVolume3TrulyEmpty &&
            !_showHiddenItems &&
            (hiddenInChapterCount > 0 ||
                (activeChapter == null && hiddenInVolumeCount > 0));

        final tomorrowItem = state.tomorrowPromiseItemId == null
            ? null
            : LoveBucketCatalog.findItem(state, state.tomorrowPromiseItemId!);
        final weeklyItem = state.weeklyPromiseItemId == null
            ? null
            : LoveBucketCatalog.findItem(state, state.weeklyPromiseItemId!);

        final String volumeHeaderBadge = switch (effectiveVolume) {
          BucketVolume.volume1 =>
            vol2Unlocked ? effectiveVolume.fullTitle : '恋爱百事 · NO.001–NO.100',
          BucketVolume.volume2 => effectiveVolume.fullTitle,
          BucketVolume.volume3 =>
            vol2Unlocked ? effectiveVolume.fullTitle : '我们的续篇 · 专属心愿',
        };

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: theme.statusBarIconBrightness,
            statusBarBrightness:
                theme.isLight ? Brightness.light : Brightness.dark,
            systemNavigationBarColor: theme.canvasBase,
            systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
          ),
          child: Scaffold(
            key: const Key('love_bucket_list_page'),
            backgroundColor: theme.canvasBase,
            body: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // 顶部极净导航栏（左缘严格对齐 spec.horizontalPadding）
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 6, hPad, 4),
                  child: MediaQuery.withClampedTextScaling(
                    maxScaleFactor: 1.15,
                    child: Row(
                      children: <Widget>[
                        GalleryBackButton(
                          key: const Key('bucket_back_btn'),
                          theme: theme,
                          onTap: () => _safePopRoute(context),
                        ),
                        const SizedBox(width: 6),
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
                        if (kWithYouTestLabEnabled) ...<Widget>[
                          Semantics(
                            button: true,
                            excludeSemantics: true,
                            label: '内测体验工具',
                            child: SpringPressable(
                              key: const Key('bucket_test_lab_btn'),
                              onTap: _openBucketTestLabSheet,
                              borderRadius: 999,
                              rippleColor: theme.accent,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minWidth: 44,
                                  minHeight: 44,
                                ),
                                child: Center(
                                  child: Container(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: compactToolbar ? 7 : 10,
                                      vertical: 6.5,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(999),
                                      color: theme.accent.withValues(
                                        alpha: theme.isLight ? 0.12 : 0.22,
                                      ),
                                      border: Border.all(
                                        color: theme.accent.withValues(
                                          alpha: 0.45,
                                        ),
                                        width: theme.cardBorderWidth,
                                      ),
                                    ),
                                    child: Text(
                                      '测试',
                                      maxLines: 1,
                                      softWrap: false,
                                      style: ThemeTypography.metaStyle(
                                        color: theme.accent,
                                        fontSize: 11.4,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                        ],
                        if (!isTabletLandscape) ...<Widget>[
                          _buildViewModeToggleButton(
                            theme: theme,
                            compact: compact,
                            iconOnly: compactToolbar,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Semantics(
                          button: true,
                          excludeSemantics: true,
                          label: '自定义小事',
                          child: SpringPressable(
                            key: const Key('bucket_add_custom_btn'),
                            onTap: () => _openCustomItemEditor(),
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minWidth: 44,
                                minHeight: 44,
                              ),
                              child: Center(
                                child: Container(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: compactToolbar ? 8.5 : 11,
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
                                        size: 16,
                                        color: theme.accent,
                                      ),
                                      if (!compactToolbar) ...<Widget>[
                                        const SizedBox(width: 3),
                                        Text(
                                          '自定义',
                                          maxLines: 1,
                                          softWrap: false,
                                          style: ThemeTypography.metaStyle(
                                            color: theme.textPrimary,
                                            fontSize: 11.6,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ],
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

                // 顶部卷别切换胶囊（仅非平板横屏置于顶部；平板横屏沉入左侧 260dp 章节侧轨）
                if (!isTabletLandscape)
                  Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 8),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: isTabletPortrait ? 760.0 : double.infinity,
                        ),
                        child: MediaQuery.withClampedTextScaling(
                          maxScaleFactor: 1.2,
                          child: Container(
                            key: const Key('bucket_volume_segment_bar'),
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
                              children: visibleVolumes.map((vol) {
                                final active = effectiveVolume == vol;
                                final label = vol2Unlocked
                                    ? switch (vol) {
                                        BucketVolume.volume1 => '一·初见烟火',
                                        BucketVolume.volume2 => '二·深海共鸣',
                                        BucketVolume.volume3 => '我们的续篇',
                                      }
                                    : switch (vol) {
                                        BucketVolume.volume1 => '恋爱百事',
                                        BucketVolume.volume2 => '恋爱百事',
                                        BucketVolume.volume3 => '我们的续篇',
                                      };
                                return Expanded(
                                  child: GestureDetector(
                                    key: ValueKey<String>(
                                      'bucket_volume_tab_${vol.volumeNumber}',
                                    ),
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      V3HapticsBridge.trigger('light_tap');
                                      _expandedMetadataItemId.value = null;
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
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(
                                          999,
                                        ),
                                        color: active
                                            ? theme.paperFrameBg
                                            : Colors.transparent,
                                      ),
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          label,
                                          maxLines: 1,
                                          softWrap: false,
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
                                    ),
                                  ),
                                );
                              }).toList(growable: false),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                Expanded(
                  child: Builder(
                    builder: (context) {
                      final List<Widget> gridSlivers = <Widget>[
                        // 卡片成就墙
                        if (filteredItems.isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: Center(
                              child: SingleChildScrollView(
                                padding: EdgeInsets.symmetric(
                                  horizontal: hPad,
                                  vertical: windowSpec.isCompactHeight ? 12 : 24,
                                ),
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 420,
                                  ),
                                  child: OpticalSurfaceCard(
                                    theme: theme,
                                    color: theme.paperFrameBg,
                                    borderRadius: 22,
                                    compact: true,
                                    padding: EdgeInsets.symmetric(
                                      horizontal: 22,
                                      vertical: windowSpec.isCompactHeight
                                          ? 18
                                          : 26,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        Container(
                                          width: 58,
                                          height: 58,
                                          alignment: Alignment.center,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            gradient: RadialGradient(
                                              colors: <Color>[
                                                theme.accent.withValues(
                                                  alpha: theme.isLight
                                                      ? 0.18
                                                      : 0.26,
                                                ),
                                                theme.accent.withValues(
                                                  alpha: 0.03,
                                                ),
                                              ],
                                            ),
                                            border: Border.all(
                                              color: theme.accent.withValues(
                                                alpha: 0.24,
                                              ),
                                              width: 0.7,
                                            ),
                                          ),
                                          child: Icon(
                                            isVolume3TrulyEmpty
                                                ? Icons.auto_awesome_outlined
                                                : (hiddenBlockingEmpty
                                                      ? Icons
                                                            .visibility_off_outlined
                                                      : Icons
                                                            .filter_list_off_rounded),
                                            size: 24,
                                            color: theme.accent,
                                          ),
                                        ),
                                        const SizedBox(height: 14),
                                        Text(
                                          isVolume3TrulyEmpty
                                              ? '我们的续篇还空着'
                                              : (hiddenBlockingEmpty
                                                    ? (activeChapter == null &&
                                                              _statusFilter ==
                                                                  _BucketStatusFilter
                                                                      .all
                                                          ? '当前条目已全部隐藏'
                                                          : '当前筛选下暂无可见条目')
                                                    : '当前筛选下暂无条目'),
                                          textAlign: TextAlign.center,
                                          style:
                                              ThemeTypography.sectionHeadingStyle(
                                            color: theme.textPrimary,
                                            fontSize: 16,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          isVolume3TrulyEmpty
                                              ? '写下只属于你们的专属小事，等未来的某一天一起点亮'
                                              : (hiddenBlockingEmpty
                                                    ? '本卷有 ${hiddenInChapterCount > 0 ? hiddenInChapterCount : hiddenInVolumeCount} 件已隐藏小事，轻点下方即可重新显示并找回'
                                                    : '可以切换其他篇章或状态，继续探索清单里的温柔约定'),
                                          textAlign: TextAlign.center,
                                          style: ThemeTypography.metaStyle(
                                            color: theme.textSecondary,
                                            fontSize: 12.5,
                                            height: 1.5,
                                          ),
                                        ),
                                        const SizedBox(height: 16),
                                        SpringPressable(
                                          key: ValueKey<String>(
                                            isVolume3TrulyEmpty
                                                ? 'bucket_empty_add_custom_cta'
                                                : (hiddenBlockingEmpty
                                                      ? 'bucket_empty_show_hidden_cta'
                                                      : 'bucket_empty_reset_filter_cta'),
                                          ),
                                          onTap: isVolume3TrulyEmpty
                                              ? () => _openCustomItemEditor()
                                              : () {
                                                  _expandedMetadataItemId
                                                          .value =
                                                      null;
                                                  setState(() {
                                                    if (hiddenBlockingEmpty) {
                                                      _showHiddenItems = true;
                                                    }
                                                    _statusFilter =
                                                        _BucketStatusFilter.all;
                                                    _selectedChapter = null;
                                                  });
                                                },
                                          borderRadius: 999,
                                          rippleColor: theme.accent,
                                          child: Container(
                                            constraints: const BoxConstraints(
                                              minHeight: 44,
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 18,
                                              vertical: 10,
                                            ),
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                              color: theme.controlActiveBg,
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              children: <Widget>[
                                                Text(
                                                  isVolume3TrulyEmpty
                                                      ? '+ 写下第一条续篇心愿'
                                                      : (hiddenBlockingEmpty
                                                            ? '显示已隐藏项'
                                                            : '查看全部条目'),
                                                  style:
                                                      ThemeTypography.metaStyle(
                                                        color: theme
                                                            .controlActiveFg,
                                                        fontSize: 12.5,
                                                        fontWeight:
                                                            FontWeight.w600,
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
                            ),
                          )
                        else if (_useListView) ...<Widget>[
                          if (isTabletLandscape)
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(8, 0, hPad, 8),
                              sliver: SliverGrid.builder(
                                itemCount: filteredItems.length,
                                gridDelegate:
                                    SliverGridDelegateWithFixedCrossAxisCount(
                                      crossAxisCount: 2,
                                      crossAxisSpacing: 10,
                                      mainAxisSpacing: 10,
                                      mainAxisExtent:
                                          (78.0 + (clampedScale - 1.0) * 28.0)
                                              .clamp(76.0, 104.0),
                                    ),
                                itemBuilder: (context, index) {
                                  final item = filteredItems[index];
                                  final rec = state.completionOf(item.id);
                                  final isHidden = state.isHidden(item.id);
                                  final dualActivity = _resolveDualActivity(
                                    item.id,
                                  );
                                  final resolved = rec == null
                                      ? (
                                          state: _BucketPhotoVisualState.none,
                                          entry: null,
                                        )
                                      : _resolvePhotoState(
                                          rec,
                                          publicById,
                                          vaultIdSet,
                                        );
                                  final pills = _buildListRowMetadataPills(
                                    item: item,
                                    record: rec,
                                    state: state,
                                    photoEntry: resolved.entry,
                                    dualActivity: dualActivity,
                                  );
                                  return _BucketMetadataListRow(
                                    key: ValueKey<String>(
                                      'bucket_list_row_${item.id}',
                                    ),
                                    item: item,
                                    completed:
                                        rec != null || dualActivity.myDualDone,
                                    partnerCompleted: dualActivity.partnerDone,
                                    isHidden: isHidden,
                                    hasPromise:
                                        state.weeklyPromiseItemId == item.id ||
                                        state.tomorrowPromiseItemId == item.id,
                                    pills: pills,
                                    expandedItemIdListenable:
                                        _expandedMetadataItemId,
                                    theme: theme,
                                    compact: false,
                                    inGrid: true,
                                    onTap: () => _handleBucketItemTap(
                                      item,
                                      rec,
                                      resolved,
                                    ),
                                    onLongPress: () =>
                                        _openItemOptionsSheet(item),
                                    onTogglePills: () =>
                                        _toggleExpandedMetadata(item.id),
                                  );
                                },
                              ),
                            )
                          else
                            SliverPadding(
                              padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 6),
                              sliver: SliverList.builder(
                                itemCount: filteredItems.length,
                                itemBuilder: (context, index) {
                                  final item = filteredItems[index];
                                  final rec = state.completionOf(item.id);
                                  final isHidden = state.isHidden(item.id);
                                  final dualActivity = _resolveDualActivity(
                                    item.id,
                                  );
                                  final resolved = rec == null
                                      ? (
                                          state: _BucketPhotoVisualState.none,
                                          entry: null,
                                        )
                                      : _resolvePhotoState(
                                          rec,
                                          publicById,
                                          vaultIdSet,
                                        );
                                  final pills = _buildListRowMetadataPills(
                                    item: item,
                                    record: rec,
                                    state: state,
                                    photoEntry: resolved.entry,
                                    dualActivity: dualActivity,
                                  );
                                  final Widget rowCard = _BucketMetadataListRow(
                                    key: ValueKey<String>(
                                      'bucket_list_row_${item.id}',
                                    ),
                                    item: item,
                                    completed:
                                        rec != null || dualActivity.myDualDone,
                                    partnerCompleted: dualActivity.partnerDone,
                                    isHidden: isHidden,
                                    hasPromise:
                                        state.weeklyPromiseItemId == item.id ||
                                        state.tomorrowPromiseItemId == item.id,
                                    pills: pills,
                                    expandedItemIdListenable:
                                        _expandedMetadataItemId,
                                    theme: theme,
                                    compact: compact,
                                    inGrid: false,
                                    onTap: () => _handleBucketItemTap(
                                      item,
                                      rec,
                                      resolved,
                                    ),
                                    onLongPress: () =>
                                        _openItemOptionsSheet(item),
                                    onTogglePills: () =>
                                        _toggleExpandedMetadata(item.id),
                                  );
                                  if (windowSpec.isPhoneLandscape) {
                                    return Center(
                                      child: ConstrainedBox(
                                        constraints: BoxConstraints(
                                          maxWidth: math.min(
                                            640.0,
                                            effectiveGridAreaWidth,
                                          ),
                                        ),
                                        child: rowCard,
                                      ),
                                    );
                                  }
                                  return rowCard;
                                },
                              ),
                            ),
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(
                                isTabletLandscape ? 8 : hPad,
                                8,
                                hPad,
                                effectiveVolume == BucketVolume.volume1 &&
                                        !vol2Unlocked
                                    ? 6
                                    : 22,
                              ),
                              child: Text(
                                '轻点右侧叠放标签可展开详情',
                                key: const Key('bucket_list_metadata_hint'),
                                textAlign: TextAlign.center,
                                style: ThemeTypography.metaStyle(
                                  color: theme.textSecondary.withValues(
                                    alpha: 0.78,
                                  ),
                                  fontSize: 11.4,
                                ),
                              ),
                            ),
                          ),
                        ]
                        else
                          SliverPadding(
                            padding: EdgeInsets.fromLTRB(
                              isTabletLandscape ? 8 : hPad,
                              0,
                              hPad,
                              effectiveVolume == BucketVolume.volume1 &&
                                      !vol2Unlocked
                                  ? 12
                                  : 24,
                            ),
                            sliver: SliverGrid.builder(
                              itemCount: filteredItems.length,
                              gridDelegate:
                                  SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: gridColumns,
                                    crossAxisSpacing: 10,
                                    mainAxisSpacing: 10,
                                    mainAxisExtent: gridMainAxisExtent,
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
                                        vaultIdSet,
                                      );
                                return _BucketAchievementCard(
                                  key: ValueKey<String>(
                                    'bucket_card_${item.id}',
                                  ),
                                  item: item,
                                  record: rec,
                                  isHidden: isHidden,
                                  isTodayCompleted: widget.ritualsStore
                                      .isCompletedToday(item.id, now),
                                  isTomorrowPromise:
                                      state.tomorrowPromiseItemId == item.id,
                                  isWeeklyPromise:
                                      state.weeklyPromiseItemId == item.id,
                                  photoState: resolved.state,
                                  photoEntry: resolved.entry,
                                  theme: theme,
                                  screenWidth: isTabletLandscape
                                      ? effectiveGridAreaWidth
                                      : safeScreenWidth,
                                  dpr: dpr,
                                  onTap: () =>
                                      _handleBucketItemTap(item, rec, resolved),
                                  onLongPress: () =>
                                      _openItemOptionsSheet(item),
                                );
                              },
                            ),
                          ),

                        // 档位 A 尾页隐秘诗句伏笔（仅未解锁第二卷时安静出现在第 100 件页尾，严禁剧透卷名）
                        if (effectiveVolume == BucketVolume.volume1 &&
                            !vol2Unlocked)
                          SliverToBoxAdapter(
                            child: _buildHiddenChapterFooterForeshadow(
                              theme: theme,
                              hPad: hPad,
                              vol1DoneCount: vol1DoneCount,
                              vol1Full: vol1Full,
                            ),
                          ),
                      ];

                      if (isTabletLandscape) {
                        return Row(
                          key: const Key('bucket_tablet_landscape_split'),
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            SizedBox(
                              width: leftRailOuterWidth,
                              child: Padding(
                                padding: EdgeInsets.fromLTRB(hPad, 8, 8, 20),
                                child: Container(
                                  key: const Key('split_left_pane_top'),
                                  decoration: BoxDecoration(
                                    color: theme.cardSurfaceBg,
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color: theme.cardBorderColor,
                                      width: theme.cardBorderWidth,
                                    ),
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(20),
                                    child: SingleChildScrollView(
                                      key: const PageStorageKey<String>(
                                        'bucket_side_rail_scroll',
                                      ),
                                      physics: const BouncingScrollPhysics(
                                        parent: AlwaysScrollableScrollPhysics(),
                                      ),
                                      padding: const EdgeInsets.fromLTRB(
                                        14,
                                        14,
                                        14,
                                        18,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: <Widget>[
                                          // 视图切换（画廊 / 清单 · 默认照片画廊墙 2B）
                                          _buildViewModeToggleButton(
                                            theme: theme,
                                            compact: false,
                                            iconOnly: false,
                                            fullWidth: true,
                                          ),
                                          const SizedBox(height: 10),
                                          // 卷别切换（零剧透 · 无硬边框柔和分组）
                                          Container(
                                            key: const Key(
                                              'bucket_volume_segment_bar',
                                            ),
                                            padding: const EdgeInsets.all(3),
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                              color: theme.surfaceSecondary,
                                            ),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: visibleVolumes.map((vol) {
                                                final active =
                                                    effectiveVolume == vol;
                                                final label = vol2Unlocked
                                                    ? switch (vol) {
                                                        BucketVolume.volume1 =>
                                                          '一·初见烟火',
                                                        BucketVolume.volume2 =>
                                                          '二·深海共鸣',
                                                        BucketVolume.volume3 =>
                                                          '我们的续篇',
                                                      }
                                                    : switch (vol) {
                                                        BucketVolume.volume1 =>
                                                          '恋爱百事',
                                                        BucketVolume.volume2 =>
                                                          '恋爱百事',
                                                        BucketVolume.volume3 =>
                                                          '我们的续篇',
                                                      };
                                                return Semantics(
                                                  button: true,
                                                  selected: active,
                                                  label: label,
                                                  child: GestureDetector(
                                                    key: ValueKey<String>(
                                                      'bucket_volume_tab_${vol.volumeNumber}',
                                                    ),
                                                    behavior:
                                                        HitTestBehavior.opaque,
                                                    onTap: () {
                                                      V3HapticsBridge.trigger(
                                                        'light_tap',
                                                      );
                                                      _expandedMetadataItemId
                                                              .value =
                                                          null;
                                                      setState(() {
                                                        _selectedVolume = vol;
                                                        _selectedChapter = null;
                                                      });
                                                    },
                                                    child: Container(
                                                      constraints:
                                                          const BoxConstraints(
                                                            minHeight: 44,
                                                          ),
                                                      alignment:
                                                          Alignment.centerLeft,
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                            horizontal: 10,
                                                            vertical: 10,
                                                          ),
                                                      decoration: BoxDecoration(
                                                        borderRadius:
                                                            BorderRadius.circular(
                                                              11,
                                                            ),
                                                        color: active
                                                            ? theme.paperFrameBg
                                                            : Colors
                                                                  .transparent,
                                                      ),
                                                      child: Text(
                                                        label,
                                                        maxLines: 1,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style:
                                                            ThemeTypography.metaStyle(
                                                              color: active
                                                                  ? theme
                                                                        .textPrimary
                                                                  : theme
                                                                        .textSecondary,
                                                              fontSize: 12.2,
                                                              fontWeight: active
                                                                  ? FontWeight
                                                                        .w600
                                                                  : FontWeight
                                                                        .w500,
                                                            ),
                                                      ),
                                                    ),
                                                  ),
                                                );
                                              }).toList(growable: false),
                                            ),
                                          ),
                                          const SizedBox(height: 12),
                                          // 进度摘要与操作卡（去描边套娃，柔和内分组）
                                          Container(
                                            key: const Key(
                                              'bucket_progress_card',
                                            ),
                                            padding: const EdgeInsets.all(13),
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(16),
                                              color: theme.surfaceSecondary
                                                  .withValues(
                                                alpha:
                                                    theme.isLight ? 0.62 : 0.72,
                                              ),
                                            ),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: <Widget>[
                                                Text(
                                                  volumeHeaderBadge,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style:
                                                      ThemeTypography.metaStyle(
                                                        color: theme.accent,
                                                        fontSize: 10.8,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                      ),
                                                ),
                                                const SizedBox(height: 3),
                                                Text(
                                                  '已点亮 $completedTotal / $totalCount',
                                                  key: const Key(
                                                    'bucket_progress_count_label',
                                                  ),
                                                  style:
                                                      ThemeTypography.titleStyle(
                                                        color:
                                                            theme.textPrimary,
                                                        fontSize: 19,
                                                      ).copyWith(
                                                        fontFeatures:
                                                            ThemeTypography
                                                                .tabularFigures,
                                                      ),
                                                ),
                                                const SizedBox(height: 8),
                                                ClipRRect(
                                                  borderRadius:
                                                      BorderRadius.circular(99),
                                                  child: Container(
                                                    height: 5,
                                                    color:
                                                        theme.surfaceSecondary,
                                                    alignment:
                                                        Alignment.centerLeft,
                                                    child:
                                                        FractionallySizedBox(
                                                      widthFactor:
                                                          progressRatio,
                                                      child: Container(
                                                        color: theme.accent,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                if (tomorrowItem != null ||
                                                    weeklyItem !=
                                                        null) ...<Widget>[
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
                                                              _openLightUpFlow(
                                                                weeklyItem,
                                                              ),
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
                                                              _openLightUpFlow(
                                                                tomorrowItem,
                                                              ),
                                                        ),
                                                    ],
                                                  ),
                                                ],
                                                if (effectiveVolume ==
                                                        BucketVolume.volume1 &&
                                                    vol1Full &&
                                                    !vol2Unlocked) ...<Widget>[
                                                  const SizedBox(height: 10),
                                                  Semantics(
                                                    button: true,
                                                    label:
                                                        '100 帧光影已落定，轻触火漆拆封未知新章',
                                                    child: SpringPressable(
                                                      key: const Key(
                                                        'bucket_banner_unseal_hidden_btn',
                                                      ),
                                                      onTap:
                                                          _showVolume2UnlockCeremonyOverlay,
                                                      borderRadius: 14,
                                                      rippleColor: theme.accent,
                                                      child: Container(
                                                        constraints:
                                                            const BoxConstraints(
                                                              minHeight: 44,
                                                            ),
                                                        padding:
                                                            const EdgeInsets.symmetric(
                                                              horizontal: 10,
                                                              vertical: 9,
                                                            ),
                                                        decoration:
                                                            BoxDecoration(
                                                              borderRadius:
                                                                  BorderRadius.circular(
                                                                    14,
                                                                  ),
                                                              color: theme
                                                                  .accent
                                                                  .withValues(
                                                                    alpha: theme
                                                                            .isLight
                                                                        ? 0.12
                                                                        : 0.22,
                                                                  ),
                                                              border:
                                                                  Border.all(
                                                                    color: theme
                                                                        .accent
                                                                        .withValues(
                                                                          alpha:
                                                                              0.4,
                                                                        ),
                                                                    width: theme
                                                                        .cardBorderWidth,
                                                                  ),
                                                            ),
                                                        child: Row(
                                                          children: <Widget>[
                                                            const WaxSealMedallionWidget(
                                                              style: WaxSealStyle
                                                                  .amberHearts,
                                                              size: 20,
                                                            ),
                                                            const SizedBox(
                                                              width: 7,
                                                            ),
                                                            Expanded(
                                                              child: Text(
                                                                '满 100 拆封未知新章',
                                                                maxLines: 2,
                                                                overflow:
                                                                    TextOverflow
                                                                        .ellipsis,
                                                                style:
                                                                    ThemeTypography.metaStyle(
                                                                      color: theme
                                                                          .textPrimary,
                                                                      fontSize:
                                                                          11.4,
                                                                      fontWeight:
                                                                          FontWeight
                                                                              .w600,
                                                                    ),
                                                              ),
                                                            ),
                                                            Icon(
                                                              Icons
                                                                  .chevron_right_rounded,
                                                              size: 16,
                                                              color:
                                                                  theme.accent,
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                                const SizedBox(height: 10),
                                                Wrap(
                                                  spacing: 6,
                                                  runSpacing: 6,
                                                  children: <Widget>[
                                                    Semantics(
                                                      button: true,
                                                      label: '灵感抽签',
                                                      child: SpringPressable(
                                                        key: const Key(
                                                          'bucket_inspiration_draw_btn',
                                                        ),
                                                        onTap:
                                                            _openInspirationDrawDialog,
                                                        borderRadius: 999,
                                                        rippleColor:
                                                            theme.accent,
                                                        child: Container(
                                                          constraints:
                                                              const BoxConstraints(
                                                                minHeight: 40,
                                                              ),
                                                          padding:
                                                              const EdgeInsets.symmetric(
                                                                horizontal: 12,
                                                                vertical: 8,
                                                              ),
                                                          alignment:
                                                              Alignment.center,
                                                          decoration:
                                                              BoxDecoration(
                                                                borderRadius:
                                                                    BorderRadius.circular(
                                                                      999,
                                                                    ),
                                                                color: theme
                                                                    .accent
                                                                    .withValues(
                                                                      alpha: theme
                                                                              .isLight
                                                                          ? 0.12
                                                                          : 0.22,
                                                                    ),
                                                              ),
                                                          child: Text(
                                                            '灵感抽签',
                                                            style:
                                                                ThemeTypography.metaStyle(
                                                                  color: theme
                                                                      .accent,
                                                                  fontSize:
                                                                      11.4,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w600,
                                                                ),
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                    Semantics(
                                                      button: true,
                                                      label: '导出战报',
                                                      child: SpringPressable(
                                                        key: const Key(
                                                          'bucket_export_poster_btn',
                                                        ),
                                                        onTap: () =>
                                                            showBucketPosterExportSheet(
                                                              context,
                                                              theme: theme,
                                                              libraryStore: widget
                                                                  .libraryStore,
                                                              ritualsStore: widget
                                                                  .ritualsStore,
                                                            ),
                                                        borderRadius: 999,
                                                        rippleColor:
                                                            theme.accent,
                                                        child: Container(
                                                          constraints:
                                                              const BoxConstraints(
                                                                minHeight: 40,
                                                              ),
                                                          padding:
                                                              const EdgeInsets.symmetric(
                                                                horizontal: 12,
                                                                vertical: 8,
                                                              ),
                                                          alignment:
                                                              Alignment.center,
                                                          decoration:
                                                              BoxDecoration(
                                                                borderRadius:
                                                                    BorderRadius.circular(
                                                                      999,
                                                                    ),
                                                                color: theme
                                                                    .surfaceSecondary,
                                                              ),
                                                          child: Text(
                                                            '战报',
                                                            style:
                                                                ThemeTypography.metaStyle(
                                                                  color: theme
                                                                      .textPrimary,
                                                                  fontSize:
                                                                      11.4,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w500,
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
                                          const SizedBox(height: 12),
                                          // 状态筛选
                                          Text(
                                            '状态筛选',
                                            style: ThemeTypography.metaStyle(
                                              color: theme.textSecondary,
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          const SizedBox(height: 6),
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 6,
                                            children: <Widget>[
                                              for (final f
                                                  in _BucketStatusFilter.values)
                                                _buildStatusPill(f, theme),
                                            ],
                                          ),
                                          if (state.hiddenIds
                                              .isNotEmpty) ...<Widget>[
                                            const SizedBox(height: 10),
                                            Semantics(
                                              button: true,
                                              toggled: _showHiddenItems,
                                              excludeSemantics: true,
                                              label: _showHiddenItems
                                                  ? '收起已隐藏'
                                                  : '已隐藏 ${state.hiddenIds.length} 项',
                                              child: SpringPressable(
                                                key: const Key(
                                                  'bucket_toggle_hidden_btn',
                                                ),
                                                onTap: () {
                                                  V3HapticsBridge.trigger(
                                                    'light_tap',
                                                  );
                                                  _expandedMetadataItemId
                                                          .value =
                                                      null;
                                                  setState(
                                                    () => _showHiddenItems =
                                                        !_showHiddenItems,
                                                  );
                                                },
                                                borderRadius: 12,
                                                rippleColor: theme.accent,
                                                child: Container(
                                                  constraints:
                                                      const BoxConstraints(
                                                        minHeight: 44,
                                                      ),
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 10,
                                                        vertical: 9,
                                                      ),
                                                  decoration: BoxDecoration(
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          12,
                                                        ),
                                                    color: _showHiddenItems
                                                        ? theme.accentSoft
                                                        : theme
                                                              .surfaceSecondary,
                                                  ),
                                                  child: Row(
                                                    children: <Widget>[
                                                      Icon(
                                                        _showHiddenItems
                                                            ? Icons
                                                                  .visibility_off_outlined
                                                            : Icons
                                                                  .visibility_outlined,
                                                        size: 15,
                                                        color: _showHiddenItems
                                                            ? theme.accent
                                                            : theme
                                                                  .textSecondary,
                                                      ),
                                                      const SizedBox(width: 7),
                                                      Expanded(
                                                        child: Text(
                                                          _showHiddenItems
                                                              ? '收起已隐藏'
                                                              : '已隐藏 · ${state.hiddenIds.length}',
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style:
                                                              ThemeTypography.metaStyle(
                                                                color:
                                                                    _showHiddenItems
                                                                    ? theme
                                                                          .accent
                                                                    : theme
                                                                          .textSecondary,
                                                                fontSize: 11.8,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w600,
                                                              ),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                          if (effectiveVolume !=
                                              BucketVolume.volume3) ...<Widget>[
                                            const SizedBox(height: 14),
                                            Text(
                                              '篇章目录',
                                              style: ThemeTypography.metaStyle(
                                                color: theme.textSecondary,
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const SizedBox(height: 6),
                                            Wrap(
                                              spacing: 6,
                                              runSpacing: 6,
                                              children: <Widget>[
                                                _buildChapterChip(
                                                  null,
                                                  '全部篇章',
                                                  theme,
                                                ),
                                                for (final ch in volumeChapters)
                                                  _buildChapterChip(
                                                    ch,
                                                    ch.label,
                                                    theme,
                                                  ),
                                              ],
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: KeyedSubtree(
                                  key: const Key('split_right_pane_top'),
                                  child: CustomScrollView(
                                    key: PageStorageKey<String>(
                                      'bucket_tablet_right_${_useListView ? 'list' : 'gallery'}_scroll',
                                    ),
                                    controller: _scrollController,
                                    scrollCacheExtent:
                                        windowSpec.scrollCacheExtentSpec,
                                    physics: const BouncingScrollPhysics(
                                      parent: AlwaysScrollableScrollPhysics(),
                                    ),
                                    slivers: gridSlivers,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        );
                      }

                      final Widget mobileAndPortraitScroll = CustomScrollView(
                        key: PageStorageKey<String>(
                          'bucket_portrait_${_useListView ? 'list' : 'gallery'}_scroll',
                        ),
                        controller: _scrollController,
                        scrollCacheExtent: windowSpec.scrollCacheExtentSpec,
                        physics: const BouncingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics(),
                        ),
                        slivers: <Widget>[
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
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: <Widget>[
                                    Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.end,
                                      children: <Widget>[
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: <Widget>[
                                              Text(
                                                volumeHeaderBadge,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style:
                                                    ThemeTypography.metaStyle(
                                                      color: theme.accent,
                                                      fontSize: 11,
                                                      fontWeight:
                                                          FontWeight.w600,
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
                                                style:
                                                    ThemeTypography.titleStyle(
                                                      color: theme.textPrimary,
                                                      fontSize:
                                                          compact ? 20 : 22,
                                                    ).copyWith(
                                                      fontFeatures:
                                                          ThemeTypography
                                                              .tabularFigures,
                                                    ),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                effectiveVolume ==
                                                            BucketVolume
                                                                .volume2 &&
                                                        widget.ritualsStore
                                                            .hasActiveVolume2UnlockBonus(
                                                              now,
                                                            )
                                                    ? '新卷启封礼遇 · 今日可立即点亮第二卷首件小事'
                                                    : todayDoneId != null
                                                    ? '今日已点亮 1 件 · 把下一份心动留给明天'
                                                    : '每日限点亮 1 件 · 慢慢走过每一份仪式感',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style:
                                                    ThemeTypography.metaStyle(
                                                      color:
                                                          theme.textSecondary,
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
                                                libraryStore:
                                                    widget.libraryStore,
                                                ritualsStore:
                                                    widget.ritualsStore,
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
                                                  style:
                                                      ThemeTypography.metaStyle(
                                                        color:
                                                            theme.textPrimary,
                                                        fontSize: 11.4,
                                                        fontWeight:
                                                            FontWeight.w500,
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
                                              onTap: () => _openLightUpFlow(
                                                tomorrowItem,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ],
                                    // 满 100/100 且暂未拆封时：零剧透卷名，温和提示可轻触火漆拆封新章
                                    if (effectiveVolume ==
                                            BucketVolume.volume1 &&
                                        vol1Full &&
                                        !vol2Unlocked) ...<Widget>[
                                      const SizedBox(height: 10),
                                      SpringPressable(
                                        key: const Key(
                                          'bucket_banner_unseal_hidden_btn',
                                        ),
                                        onTap: _showVolume2UnlockCeremonyOverlay,
                                        borderRadius: 14,
                                        rippleColor: theme.accent,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 9,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius: BorderRadius.circular(
                                              14,
                                            ),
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
                                              const WaxSealMedallionWidget(
                                                style: WaxSealStyle.amberHearts,
                                                size: 20,
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: Text(
                                                  '100 帧光影已落定 · 轻触火漆拆封未知新章',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style:
                                                      ThemeTypography.metaStyle(
                                                        color:
                                                            theme.textPrimary,
                                                        fontSize: 11.6,
                                                        fontWeight:
                                                            FontWeight.w600,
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
                                                alpha:
                                                    theme.isLight ? 0.12 : 0.22,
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
                                                  style:
                                                      ThemeTypography.metaStyle(
                                                        color: theme.accent,
                                                        fontSize: 11.6,
                                                        fontWeight:
                                                            FontWeight.w600,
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
                                          Semantics(
                                            button: true,
                                            toggled: _showHiddenItems,
                                            excludeSemantics: true,
                                            label: _showHiddenItems
                                                ? '收起已隐藏'
                                                : '已隐藏 ${state.hiddenIds.length} 项',
                                            child: GestureDetector(
                                              key: const Key(
                                                'bucket_toggle_hidden_btn',
                                              ),
                                              behavior: HitTestBehavior.opaque,
                                              onTap: () {
                                                V3HapticsBridge.trigger(
                                                  'light_tap',
                                                );
                                                _expandedMetadataItemId.value =
                                                    null;
                                                setState(
                                                  () => _showHiddenItems =
                                                      !_showHiddenItems,
                                                );
                                              },
                                              child: ConstrainedBox(
                                                constraints:
                                                    const BoxConstraints(
                                                      minWidth: 44,
                                                      minHeight: 44,
                                                    ),
                                                child: Center(
                                                  child: Container(
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                          horizontal: 10,
                                                          vertical: 6,
                                                        ),
                                                    decoration: BoxDecoration(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            999,
                                                          ),
                                                      color: _showHiddenItems
                                                          ? theme.accentSoft
                                                          : theme
                                                                .surfaceSecondary,
                                                    ),
                                                    child: Text(
                                                      _showHiddenItems
                                                          ? '收起已隐藏'
                                                          : '已隐藏 · ${state.hiddenIds.length}',
                                                      maxLines: 1,
                                                      softWrap: false,
                                                      style:
                                                          ThemeTypography.metaStyle(
                                                            color:
                                                                _showHiddenItems
                                                                ? theme.accent
                                                                : theme
                                                                      .textSecondary,
                                                            fontSize: 11.2,
                                                            fontWeight:
                                                                FontWeight.w500,
                                                          ),
                                                    ),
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

                          // 篇章横滑切换胶囊（续篇页隐藏）
                          if (effectiveVolume != BucketVolume.volume3)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  physics: const BouncingScrollPhysics(),
                                  padding: EdgeInsets.symmetric(
                                    horizontal: hPad,
                                  ),
                                  child: Row(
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

                          ...gridSlivers,
                        ],
                      );

                      if (isTabletPortrait) {
                        return Center(
                          child: ConstrainedBox(
                            key: const Key('bucket_tablet_portrait_stage'),
                            constraints: const BoxConstraints(maxWidth: 760.0),
                            child: mobileAndPortraitScroll,
                          ),
                        );
                      }
                      return mobileAndPortraitScroll;
                    },
                  ),
                ),
              ],
            ),
          ),
          ),
        );
      },
    );
  }

  /// 档位 A 页尾隐秘诗句伏笔：极淡迷你火漆印记 + 一行轻诗（绝不剧透“第二卷”或“深海与共鸣”）。
  Widget _buildHiddenChapterFooterForeshadow({
    required AdaptivePhotoTheme theme,
    required double hPad,
    required int vol1DoneCount,
    required bool vol1Full,
  }) {
    final remaining = math.max(0, LoveBucketCatalog.volume1.length - vol1DoneCount);
    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 14, hPad, 34),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 580),
          child: GestureDetector(
            key: const Key('bucket_hidden_chapter_foreshadow'),
        behavior: HitTestBehavior.opaque,
        onTap: () {
          V3HapticsBridge.trigger('light_tap');
          if (vol1Full) {
            unawaited(_showVolume2UnlockCeremonyOverlay());
          } else {
            GlassToast.show(
              context,
              '还有 $remaining 帧温柔待收集 · 满 100 件后自动开启未知新章',
              theme: theme,
              icon: Icons.auto_awesome_outlined,
            );
          }
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            color: theme.cardSurfaceBg.withValues(alpha: 0.72),
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              WaxSealMedallionWidget(
                style: WaxSealStyle.amberHearts,
                size: 30,
                opacity: vol1Full ? 0.92 : 0.44,
              ),
              const SizedBox(height: 10),
              Text(
                '当第 100 帧光影落定，下一页故事将为你拆封',
                textAlign: TextAlign.center,
                style: ThemeTypography.metaStyle(
                  color: theme.textSecondary.withValues(alpha: 0.88),
                  fontSize: 11.8,
                  fontWeight: FontWeight.w500,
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

  Widget _buildPromiseChip({
    required Key key,
    required String prefix,
    required BucketListItemDef item,
    required AdaptivePhotoTheme theme,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      label: '$prefix：${item.title}',
      child: GestureDetector(
        key: key,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 36),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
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
      ),
    );
  }

  Widget _buildChapterChip(
    BucketChapter? chapter,
    String label,
    AdaptivePhotoTheme theme,
  ) {
    final active = _selectedChapter == chapter;
    return Semantics(
      button: true,
      selected: active,
      label: label,
      child: SpringPressable(
        key: ValueKey<String>(
          'bucket_chapter_${chapter?.storageKey ?? 'all'}',
        ),
        onTap: () {
          V3HapticsBridge.trigger('light_tap');
          _expandedMetadataItemId.value = null;
          setState(() => _selectedChapter = chapter);
        },
        borderRadius: 999,
        rippleColor: theme.accent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Center(
            child: Container(
              constraints: const BoxConstraints(minHeight: 36),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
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
    return Semantics(
      button: true,
      selected: active,
      excludeSemantics: true,
      label: label,
      child: GestureDetector(
        key: ValueKey<String>('bucket_status_${filter.name}'),
        behavior: HitTestBehavior.opaque,
        onTap: () {
          V3HapticsBridge.trigger('light_tap');
          _expandedMetadataItemId.value = null;
          setState(() => _statusFilter = filter);
        },
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          child: Center(
            child: Container(
              constraints: const BoxConstraints(minHeight: 36),
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: active ? theme.controlActiveBg : theme.surfaceSecondary,
              ),
              child: Text(
                label,
                style: ThemeTypography.metaStyle(
                  color: active ? theme.controlActiveFg : theme.textSecondary,
                  fontSize: 11.4,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 满 100/100 电影级「隐藏卷火漆启封」全屏仪式弹层：
/// - 破蜡前绝不剧透卷名；
/// - 点击或长按中央琥珀火漆触发 120Hz 裂纹蔓延 + 星尘蜡屑迸散（`reduceMotion` 下优雅淡入）；
/// - 破蜡后首次揭晓《第二卷 · 深海与共鸣（NO.101–NO.200）》并落盘解锁。
class _Volume2HiddenCeremonyOverlay extends StatefulWidget {
  const _Volume2HiddenCeremonyOverlay({
    required this.theme,
    required this.onCommitUnlock,
  });

  final AdaptivePhotoTheme theme;
  final Future<bool> Function() onCommitUnlock;

  @override
  State<_Volume2HiddenCeremonyOverlay> createState() =>
      _Volume2HiddenCeremonyOverlayState();
}

class _Volume2HiddenCeremonyOverlayState
    extends State<_Volume2HiddenCeremonyOverlay>
    with TickerProviderStateMixin {
  late final AnimationController _crackCtrl;
  late final AnimationController _ambientCtrl;
  late final List<WaxBurstParticle> _particles;
  bool _crackingStarted = false;
  bool _revealed = false;
  Future<bool>? _unlockFuture;
  Timer? _crackHapticTimer;
  Timer? _sparkleHapticTimer;

  @override
  void initState() {
    super.initState();
    _crackCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 920),
    )..addStatusListener(_onCrackStatus);
    _ambientCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3200),
    );
    _particles = WaxBurstParticle.generate(20260520, count: 42);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = AppMotion.reduceMotionOf(context);
    if (!reduceMotion && !_crackingStarted && !_ambientCtrl.isAnimating) {
      _ambientCtrl.repeat();
    } else if (reduceMotion && _ambientCtrl.isAnimating) {
      _ambientCtrl.stop();
    }
  }

  @override
  void dispose() {
    _crackHapticTimer?.cancel();
    _sparkleHapticTimer?.cancel();
    _crackCtrl.removeStatusListener(_onCrackStatus);
    _crackCtrl.dispose();
    _ambientCtrl.dispose();
    super.dispose();
  }

  void _onCrackStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) {
      setState(() => _revealed = true);
    }
  }

  void _triggerBreakWax() {
    if (_crackingStarted) return;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    setState(() => _crackingStarted = true);
    _ambientCtrl.stop();

    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    _crackHapticTimer?.cancel();
    _crackHapticTimer = Timer(const Duration(milliseconds: 260), () {
      unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
      unawaited(SoundService.instance.playSfx(AppSoundEffect.glassTap));
    });
    _sparkleHapticTimer?.cancel();
    _sparkleHapticTimer = Timer(const Duration(milliseconds: 520), () {
      unawaited(HapticsService.instance.trigger(HapticCue.polaroidDrop));
      unawaited(SoundService.instance.playSfx(AppSoundEffect.sparkle));
    });

    _unlockFuture = widget.onCommitUnlock();

    if (reduceMotion) {
      _crackCtrl.value = 1.0;
      setState(() => _revealed = true);
      return;
    }
    _crackCtrl.forward(from: 0.0);
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final mediaSize = MediaQuery.sizeOf(context);
    final compact = mediaSize.width <= 345;
    final bool compactHeight = mediaSize.height < 520;
    const style = WaxSealStyle.amberHearts;

    return Scaffold(
      key: const Key('bucket_volume2_ceremony_dialog'),
      backgroundColor: Colors.transparent,
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          const Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment.center,
                    radius: 1.05,
                    colors: <Color>[
                      Color(0x24161412),
                      Color(0x6612100E),
                    ],
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 16 : 24,
                  vertical: compactHeight ? 12 : 20,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: AnimatedSwitcher(
                      duration: Duration(milliseconds: reduceMotion ? 160 : 380),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      child: _revealed
                          ? _buildRevealedCard(
                              theme,
                              compact || compactHeight,
                              style,
                            )
                          : _buildSealedMysteryCard(
                              theme,
                              compact || compactHeight,
                              style,
                            ),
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

  /// 启封前神秘卷册态（严禁剧透“第二卷”或“深海与共鸣”）
  Widget _buildSealedMysteryCard(
    AdaptivePhotoTheme theme,
    bool compact,
    WaxSealStyle style,
  ) {
    final reduceMotion = AppMotion.reduceMotionOf(context);
    return Container(
      key: const ValueKey<String>('bucket_ceremony_sealed_stage'),
      padding: EdgeInsets.fromLTRB(
        compact ? 18 : 24,
        22,
        compact ? 18 : 24,
        20,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        color: theme.paperFrameBg,
        border: Border.all(
          color: style.waxHighlight.withValues(alpha: 0.55),
          width: 1.0,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4.5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: style.waxColor.withValues(alpha: theme.isLight ? 0.12 : 0.24),
              border: Border.all(
                color: style.waxHighlight.withValues(alpha: 0.45),
                width: 0.6,
              ),
            ),
            child: Text(
              '第一卷 · 初见与烟火 · 100/100 圆满',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: theme.isLight ? style.waxShadow : style.emblemColor,
                fontSize: 11.2,
                fontWeight: FontWeight.w600,
              ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
            ),
          ),
          const SizedBox(height: 16),

          // 中央神秘封缄新卷册 + 有机立体火漆物理双半劈裂与暖金光环
          AnimatedBuilder(
            animation: Listenable.merge(<Listenable>[_crackCtrl, _ambientCtrl]),
            builder: (context, _) {
              final t = _crackCtrl.value;
              final ambientPhase = _ambientCtrl.value;
              final pulse = (!_crackingStarted && !reduceMotion)
                  ? 0.5 + 0.5 * math.sin(ambientPhase * math.pi * 2)
                  : 0.0;
              final floatY = (!_crackingStarted && !reduceMotion)
                  ? math.sin(ambientPhase * math.pi * 2) * 2.5
                  : 0.0;
              final shimmer = (!_crackingStarted && !reduceMotion)
                  ? ((ambientPhase - 0.3) / 0.42).clamp(-1.0, 1.0)
                  : -1.0;

              // 0..0.32 受压微缩 + 树枝裂纹；0.32..1.0 物理双半劈裂 + 光晕环 + 42 枚分层粒子
              final pressCrackT = (t / 0.32).clamp(0.0, 1.0);
              final splitBurstT = ((t - 0.32) / 0.68).clamp(0.0, 1.0);

              return Transform.translate(
                offset: Offset(0, floatY),
                child: SizedBox(
                  width: 230,
                  height: 170,
                  child: Stack(
                    alignment: Alignment.center,
                    clipBehavior: Clip.none,
                    children: <Widget>[
                      // 神秘纸感封缄卷册外框（破蜡后绽放柔和暖金内光）
                      Container(
                        width: 200,
                        height: 136,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(18),
                          color: theme.isLight
                              ? style.envelopeTint
                              : theme.cardSurfaceBg,
                          border: Border.all(
                            color: style.waxColor.withValues(alpha: 0.38),
                            width: 0.85,
                          ),
                          boxShadow: <BoxShadow>[
                            BoxShadow(
                              color: style.waxHighlight.withValues(
                                alpha: 0.14 + 0.24 * splitBurstT,
                              ),
                              blurRadius: 18 + 14 * splitBurstT,
                              offset: const Offset(0, 8),
                            ),
                          ],
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: style.waxHighlight.withValues(
                                  alpha: 0.32,
                                ),
                                width: 0.6,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned.fill(
                        child: WaxBreakAnimationStage(
                          style: style,
                          sealSize: 78,
                          pressAndCrackT: pressCrackT,
                          splitAndBurstT: splitBurstT,
                          ambientPulse: pulse,
                          shimmerPhase: shimmer,
                          particles: _particles,
                          sealTapKey: const Key(
                            'bucket_ceremony_seal_tap_target',
                          ),
                          onTap: _triggerBreakWax,
                          onLongPress: _triggerBreakWax,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 14),
          Text(
            '你们已共同收藏 100 个温柔瞬间 · 隐藏篇章已悄然苏醒，轻触火漆拆封新章',
            textAlign: TextAlign.center,
            style: AppTheme.bodyStyle.copyWith(
              color: theme.textPrimary,
              fontSize: compact ? 13.4 : 14.2,
              height: 1.55,
            ),
          ),
          const SizedBox(height: 18),
          SpringPressable(
            key: const Key('bucket_ceremony_confirm_unlock_btn'),
            onTap: _crackingStarted ? null : _triggerBreakWax,
            borderRadius: 999,
            rippleColor: style.waxHighlight,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: style.waxColor,
              ),
              child: Text(
                _crackingStarted ? '正在破蜡启封…' : '轻触火漆 · 拆封新章',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.bodyStyle(
                  color: style.emblemColor,
                  fontSize: 13.8,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          TextButton(
            key: const Key('bucket_ceremony_later_btn'),
            onPressed: _crackingStarted
                ? null
                : () => _safePopRoute(context, false),
            child: Text(
              '稍后再看',
              style: ThemeTypography.metaStyle(
                color: theme.textSecondary,
                fontSize: 12.2,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 破蜡后首次揭晓隐藏卷名《第二卷 · 深海与共鸣（NO.101–NO.200）》
  Widget _buildRevealedCard(
    AdaptivePhotoTheme theme,
    bool compact,
    WaxSealStyle style,
  ) {
    return Container(
      key: const ValueKey<String>('bucket_ceremony_revealed_stage'),
      padding: EdgeInsets.fromLTRB(
        compact ? 16 : 24,
        compact ? 16 : 22,
        compact ? 16 : 24,
        compact ? 14 : 20,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        color: theme.paperFrameBg,
        border: Border.all(
          color: theme.accent.withValues(alpha: 0.48),
          width: 1.0,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          WaxSealMedallionWidget(
            style: style,
            size: compact ? 44 : 56,
            brokenRemnant: true,
            opacity: 0.85,
          ),
          SizedBox(height: compact ? 8 : 12),
          Text(
            '隐藏篇章已拆封 · NO.101–NO.200',
            textAlign: TextAlign.center,
            style: ThemeTypography.metaStyle(
              color: theme.accent,
              fontSize: 11.2,
              fontWeight: FontWeight.w600,
            ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
          ),
          SizedBox(height: compact ? 4 : 6),
          Text(
            '第二卷 · 深海与共鸣',
            textAlign: TextAlign.center,
            style: AppTheme.albumTitleStyle.copyWith(
              fontSize: compact ? 18.5 : 23,
              color: theme.textPrimary,
            ),
          ),
          SizedBox(height: compact ? 6 : 8),
          Text(
            '全新 100 件高深度双人进阶挑战已为你们展开，愿每一份共鸣都被时光温柔珍藏。',
            textAlign: TextAlign.center,
            style: AppTheme.bodyStyle.copyWith(
              color: theme.textSecondary,
              fontSize: compact ? 12.2 : 13.2,
              height: 1.45,
            ),
          ),
          SizedBox(height: compact ? 10 : 14),
          Wrap(
            spacing: 5,
            runSpacing: 5,
            alignment: WrapAlignment.center,
            children: BucketChapter.volume2Chapters.map((ch) {
              return Container(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 7 : 9,
                  vertical: compact ? 3 : 4.5,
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
                  ch.label,
                  style: ThemeTypography.metaStyle(
                    color: theme.textPrimary,
                    fontSize: compact ? 10.0 : 10.8,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              );
            }).toList(growable: false),
          ),
          SizedBox(height: compact ? 12 : 18),
          SpringPressable(
            key: const Key('bucket_ceremony_open_vol2_btn'),
            onTap: () async {
              final pendingUnlock = _unlockFuture;
              if (pendingUnlock != null) {
                try {
                  await pendingUnlock;
                } catch (_) {}
              }
              if (!mounted) return;
              _safePopRoute(context, true);
            },
            borderRadius: 999,
            rippleColor: theme.accent,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: theme.controlActiveBg,
              ),
              child: Text(
                '翻开第二卷',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.bodyStyle(
                  color: theme.controlActiveFg,
                  fontSize: 13.6,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          SizedBox(height: compact ? 2 : 6),
          TextButton(
            onPressed: () => _safePopRoute(context, false),
            child: Text(
              '稍后再看',
              style: ThemeTypography.metaStyle(
                color: theme.textSecondary,
                fontSize: 12,
              ),
            ),
          ),
        ],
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
              cursorColor: theme.accent,
              style: TextStyle(color: theme.textPrimary, fontSize: 14),
              decoration: InputDecoration(
                labelText: '小事标题',
                labelStyle: TextStyle(color: theme.textSecondary),
                hintText: '例如：一起去冰岛追极光',
                hintStyle: TextStyle(
                  color: theme.textSecondary.withValues(alpha: 0.72),
                ),
                counterStyle: TextStyle(
                  color: theme.textSecondary,
                  fontSize: 11,
                ),
                enabledBorder: UnderlineInputBorder(
                  borderSide: BorderSide(color: theme.cardBorderColor),
                ),
                focusedBorder: UnderlineInputBorder(
                  borderSide: BorderSide(color: theme.accent, width: 1.4),
                ),
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              key: const Key('bucket_custom_subtitle_input'),
              controller: _subCtrl,
              maxLength: 50,
              cursorColor: theme.accent,
              style: TextStyle(color: theme.textPrimary, fontSize: 13.5),
              decoration: InputDecoration(
                labelText: '心愿副标（选填）',
                labelStyle: TextStyle(color: theme.textSecondary),
                hintText: '写一句只属于你们的期待',
                hintStyle: TextStyle(
                  color: theme.textSecondary.withValues(alpha: 0.72),
                ),
                counterStyle: TextStyle(
                  color: theme.textSecondary,
                  fontSize: 11,
                ),
                enabledBorder: UnderlineInputBorder(
                  borderSide: BorderSide(color: theme.cardBorderColor),
                ),
                focusedBorder: UnderlineInputBorder(
                  borderSide: BorderSide(color: theme.accent, width: 1.4),
                ),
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
          onPressed: () => _safePopRoute(context),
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
            _safePopRoute(context, (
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
    final double contentAlpha = isHidden ? 0.56 : 1.0;
    final Color cardBg = completed ? theme.paperFrameBg : theme.cardSurfaceBg;
    final Color effectiveCardBg = isHidden
        ? Color.alphaBlend(
            theme.canvasBase.withValues(alpha: 0.42),
            cardBg,
          )
        : cardBg;
    final Color effectiveBorderColor = (completed
            ? theme.accent.withValues(alpha: 0.42)
            : theme.cardBorderColor)
        .withValues(
          alpha: (completed ? 0.42 : theme.cardBorderColor.a) * contentAlpha,
        );

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: GestureDetector(
        onLongPress: onLongPress,
        child: SpringPressable(
          onTap: onTap,
          borderRadius: 16,
          pressedScale: 0.975,
          rippleColor: theme.accent,
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              color: effectiveCardBg,
              border: Border.all(
                color: effectiveBorderColor,
                width: completed ? 0.9 : theme.cardBorderWidth,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        item.codeLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.monoMetaStyle(
                          color: (completed ? theme.accent : theme.textSecondary)
                              .withValues(alpha: contentAlpha),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (record?.isLiveOnSite == true)
                      Flexible(
                        flex: 0,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1.5,
                          ),
                          margin: const EdgeInsets.only(left: 4, right: 4),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: const Color(0xFFD4A24C)
                                .withValues(alpha: 0.20 * contentAlpha),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.auto_awesome_rounded,
                                size: 9.5,
                                color: (theme.isLight
                                        ? const Color(0xFF946616)
                                        : const Color(0xFFF3CF88))
                                    .withValues(alpha: contentAlpha),
                              ),
                              const SizedBox(width: 2),
                              Text(
                                '现场',
                                maxLines: 1,
                                softWrap: false,
                                style: ThemeTypography.metaStyle(
                                  color: (theme.isLight
                                          ? const Color(0xFF946616)
                                          : const Color(0xFFF3CF88))
                                      .withValues(alpha: contentAlpha),
                                  fontSize: 8.8,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                    else if (isTodayCompleted)
                      Flexible(
                        flex: 0,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 4, right: 4),
                          child: Text(
                            '今日',
                            maxLines: 1,
                            softWrap: false,
                            style: ThemeTypography.metaStyle(
                              color: theme.accent.withValues(
                                alpha: contentAlpha,
                              ),
                              fontSize: 9.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      )
                    else if (isWeeklyPromise || isTomorrowPromise)
                      Flexible(
                        flex: 0,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 4, right: 4),
                          child: Text(
                            isWeeklyPromise ? '本周约' : '明日约',
                            maxLines: 1,
                            softWrap: false,
                            style: ThemeTypography.metaStyle(
                              color: theme.accent.withValues(
                                alpha: contentAlpha,
                              ),
                              fontSize: 9.2,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      )
                    else
                      const SizedBox(width: 4),
                    Icon(
                      completed
                          ? Icons.check_circle_rounded
                          : Icons.radio_button_unchecked_rounded,
                      size: 15,
                      color: completed
                          ? theme.accent.withValues(alpha: contentAlpha)
                          : theme.textSecondary.withValues(
                              alpha: 0.68 * contentAlpha,
                            ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(child: _buildVisualSlot(contentAlpha)),
                const SizedBox(height: 8),
                Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary.withValues(alpha: contentAlpha),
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
                    color: theme.textSecondary.withValues(alpha: contentAlpha),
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

  Widget _buildVisualSlot(double contentAlpha) {
    if (record == null) {
      return Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(11),
          color: theme.surfaceSecondary.withValues(
            alpha: (theme.isLight ? 0.55 : 0.42) * contentAlpha,
          ),
          border: Border.all(
            color: theme.cardBorderColor.withValues(
              alpha: theme.cardBorderColor.a * contentAlpha,
            ),
            width: theme.cardBorderWidth,
          ),
        ),
        alignment: Alignment.center,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.add_photo_alternate_outlined,
                size: 20,
                color: theme.textSecondary.withValues(
                  alpha: 0.65 * contentAlpha,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '点亮瞬间',
                style: ThemeTypography.metaStyle(
                  color: theme.textSecondary.withValues(
                    alpha: 0.72 * contentAlpha,
                  ),
                  fontSize: 10.5,
                ),
              ),
            ],
          ),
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
            sha256: photoEntry!.photo.sha256,
          ),
          fit: BoxFit.cover,
          alignment: photoEntry!.photo.smartAlignment,
          color: isHidden ? theme.canvasBase.withValues(alpha: 0.44) : null,
          colorBlendMode: isHidden ? BlendMode.srcATop : null,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _buildTextDegradedBadge(
            icon: Icons.auto_awesome_outlined,
            label: '已纪念 · 待补选照片',
            keyName: 'bucket_degraded_badge_${item.id}',
            contentAlpha: contentAlpha,
          ),
        ),
      );
    }

    if (photoState == _BucketPhotoVisualState.vaultSealed) {
      return _buildTextDegradedBadge(
        icon: Icons.lock_outline_rounded,
        label: '已点亮 · 暗室珍藏',
        keyName: 'bucket_vault_seal_${item.id}',
        contentAlpha: contentAlpha,
      );
    }

    if (photoState == _BucketPhotoVisualState.deletedDegraded) {
      return _buildTextDegradedBadge(
        icon: Icons.auto_awesome_outlined,
        label: '已纪念 · 待补选照片',
        keyName: 'bucket_degraded_badge_${item.id}',
        contentAlpha: contentAlpha,
      );
    }

    return _buildTextDegradedBadge(
      icon: Icons.favorite_outline_rounded,
      label: '已文字纪念',
      keyName: 'bucket_text_done_${item.id}',
      contentAlpha: contentAlpha,
    );
  }

  Widget _buildTextDegradedBadge({
    required IconData icon,
    required String label,
    required String keyName,
    double contentAlpha = 1.0,
  }) {
    return Container(
      key: ValueKey<String>(keyName),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(11),
        color: theme.accent.withValues(
          alpha: (theme.isLight ? 0.08 : 0.16) * contentAlpha,
        ),
        border: Border.all(
          color: theme.accent.withValues(alpha: 0.28 * contentAlpha),
          width: theme.cardBorderWidth,
        ),
      ),
      alignment: Alignment.center,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              icon,
              size: 18,
              color: theme.accent.withValues(alpha: contentAlpha),
            ),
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
    this.coupleSpaceStore,
  });

  final BuildContext hostContext;
  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final RitualsStore ritualsStore;
  final LibraryPhotoEntry entry;
  final CoupleSpaceStore? coupleSpaceStore;

  @override
  State<_BucketQuickLightSheetBody> createState() =>
      _BucketQuickLightSheetBodyState();
}

class _BucketQuickLightSheetBodyState
    extends State<_BucketQuickLightSheetBody> {
  final TextEditingController _searchCtrl = TextEditingController();
  late Listenable _sheetListenable;
  String _query = '';
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _sheetListenable = Listenable.merge(<Listenable>[
      widget.libraryStore,
      widget.ritualsStore,
      ?widget.coupleSpaceStore,
    ]);
  }

  @override
  void didUpdateWidget(covariant _BucketQuickLightSheetBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.libraryStore, widget.libraryStore) ||
        !identical(oldWidget.ritualsStore, widget.ritualsStore) ||
        !identical(oldWidget.coupleSpaceStore, widget.coupleSpaceStore)) {
      _sheetListenable = Listenable.merge(<Listenable>[
        widget.libraryStore,
        widget.ritualsStore,
        ?widget.coupleSpaceStore,
      ]);
    }
  }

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
    return AnimatedBuilder(
      animation: _sheetListenable,
      builder: (context, _) {
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: widget.libraryStore.effectiveGalleryTheme(),
          ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
        );
        final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
          context,
        );
        final screenHeight = MediaQuery.sizeOf(context).height;
        final viewInsetsBottom = isDesktopModal
            ? 0.0
            : MediaQuery.viewInsetsOf(context).bottom;
        final safeBottom = MediaQuery.paddingOf(context).bottom;
        final bottomOffset = math.max(viewInsetsBottom, safeBottom);
        final double upperH = math.max(120.0, screenHeight * 0.84);
        final double maxH = math.min(
          upperH,
          math.max(120.0, screenHeight - bottomOffset - 24.0),
        );
        final candidates = _orderedCandidates();
        final state = widget.ritualsStore.bucketList;
        final boundItemId = widget.ritualsStore.findItemBoundToPhoto(
          widget.entry.photo.id,
        );
        final boundTitle = boundItemId == null
            ? null
            : (LoveBucketCatalog.findItem(state, boundItemId)?.title ??
                boundItemId);

        return Padding(
          padding: EdgeInsets.fromLTRB(10, 0, 10, bottomOffset + 10),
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
                        Semantics(
                          button: true,
                          label: '关闭',
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => _safePopRoute(context),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minWidth: 44,
                                minHeight: 44,
                              ),
                              child: Center(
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
                    const SizedBox(height: 8),
                    Container(
                      constraints: const BoxConstraints(minHeight: 38),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 2,
                      ),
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
                        cursorColor: theme.accent,
                        style: TextStyle(color: theme.textPrimary, fontSize: 13.5),
                        decoration: InputDecoration(
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(vertical: 8),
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
                      child: BoundedLazyList(
                        itemCount: candidates.length,
                        estimatedItemExtent: 54,
                        child: ListView.separated(
                          itemCount: candidates.length,
                          separatorBuilder: (_, _) =>
                              Divider(height: 1, color: theme.dividerColor),
                          itemBuilder: (context, idx) {
                            final item = candidates[idx];
                            final done = state.isCompleted(item.id);
                            return ListTile(
                              key: ValueKey<String>(
                                'bucket_quick_item_${item.id}',
                              ),
                              dense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 2,
                                vertical: 2,
                              ),
                              leading: Text(
                                item.codeLabel,
                                style: ThemeTypography.monoMetaStyle(
                                  color: done
                                      ? theme.textSecondary
                                      : theme.accent,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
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
                                color: done
                                    ? theme.textSecondary
                                    : theme.accent,
                              ),
                              onTap: () async {
                                if (_submitting) return;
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
                                _submitting = true;
                                try {
                                  final noteText =
                                      widget.entry.photo.caption
                                          .trim()
                                          .isNotEmpty
                                      ? widget.entry.photo.caption.trim()
                                      : '把这一帧温柔瞬间收进恋爱百事志';
                                  await widget.ritualsStore.completeBucketItem(
                                    itemId: item.id,
                                    photoId: widget.entry.photo.id,
                                    albumId: widget.entry.album.albumId,
                                    photoPathSnapshot:
                                        widget.entry.photo.assetPath,
                                    note: noteText,
                                    locationLabel: widget.entry.photo.location,
                                    now: now,
                                  );
                                  final coupleStore = widget.coupleSpaceStore;
                                  bool coupleSyncFailed = false;
                                  if (coupleStore != null &&
                                      coupleStore.isPaired) {
                                    try {
                                      await coupleStore.upsertBucketPerspective(
                                        bucketItemId: item.id,
                                        note: noteText,
                                        completed: true,
                                        linkedPhotoId: widget.entry.photo.id,
                                      );
                                    } catch (_) {
                                      coupleSyncFailed = true;
                                    }
                                  }
                                  if (!context.mounted) return;
                                  _safePopRoute(context);
                                  if (widget.hostContext.mounted) {
                                    V3HapticsBridge.trigger('heart_bloom');
                                    GlassToast.show(
                                      widget.hostContext,
                                      coupleSyncFailed
                                          ? '已本地点亮「${item.title}」，双人视角待网络恢复后同步'
                                          : '已用这张照片点亮「${item.title}」',
                                      theme: theme,
                                      icon: coupleSyncFailed
                                          ? Icons.cloud_off_rounded
                                          : Icons.auto_awesome_rounded,
                                    );
                                  }
                                } finally {
                                  _submitting = false;
                                }
                              },
                            );
                          },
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
    );
  }
}

/// 仅在当前行自身的展开布尔值变化时触发单行局部刷新，
/// 彻底避免点选某行叠放胶囊时重建整页或重建其余无关清单行。
class _BucketRowExpansionScope extends StatefulWidget {
  const _BucketRowExpansionScope({
    required this.itemId,
    required this.listenable,
    required this.builder,
  });

  final String itemId;
  final ValueListenable<String?> listenable;
  final Widget Function(BuildContext context, bool expanded) builder;

  @override
  State<_BucketRowExpansionScope> createState() =>
      _BucketRowExpansionScopeState();
}

class _BucketRowExpansionScopeState extends State<_BucketRowExpansionScope> {
  late bool _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.listenable.value == widget.itemId;
    widget.listenable.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(covariant _BucketRowExpansionScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.listenable, widget.listenable)) {
      oldWidget.listenable.removeListener(_onChanged);
      widget.listenable.addListener(_onChanged);
    }
    _expanded = widget.listenable.value == widget.itemId;
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    final bool next = widget.listenable.value == widget.itemId;
    if (next != _expanded && mounted) {
      setState(() {
        _expanded = next;
      });
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _expanded);
}

/// V11.3 恋爱百事志清单视图高定行卡（还原 `mockup_11`）：
/// - 左侧 26dp 环形进度徽章（已完成/伴侣已打卡玫瑰实心对勾章 / 未完成轻断环，有约定内嵌暖金点）；
/// - 中部 `Expanded` 完整中文标题（放开 `maxLines: 2` 杜绝展开胶囊被截断为 4 字）；
/// - 右侧 `StackedMetadataPills` 叠放元信息胶囊为平行语义兄弟节点，彻底隔离双 `Semantics(button: true)` 嵌套冲突；
/// - 隐藏态纯色 alpha 降饱和（零离屏 `Opacity` `saveLayer`）。
class _BucketMetadataListRow extends StatelessWidget {
  const _BucketMetadataListRow({
    super.key,
    required this.item,
    required this.completed,
    required this.partnerCompleted,
    required this.isHidden,
    required this.hasPromise,
    required this.pills,
    required this.expandedItemIdListenable,
    required this.theme,
    required this.compact,
    required this.inGrid,
    required this.onTap,
    required this.onLongPress,
    required this.onTogglePills,
  });

  final BucketListItemDef item;
  final bool completed;
  final bool partnerCompleted;
  final bool isHidden;
  final bool hasPromise;
  final List<MetadataPillSpec> pills;
  final ValueListenable<String?> expandedItemIdListenable;
  final AdaptivePhotoTheme theme;
  final bool compact;
  final bool inGrid;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onTogglePills;

  @override
  Widget build(BuildContext context) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final double contentAlpha = isHidden ? 0.58 : 1.0;
    final Color cardBg = isHidden
        ? Color.alphaBlend(
            theme.canvasBase.withValues(alpha: 0.40),
            theme.paperFrameBg,
          )
        : theme.paperFrameBg;
    final bool anyCompleted = completed || partnerCompleted;
    final String statusLabel = completed
        ? (partnerCompleted ? '双方已打卡' : '已点亮')
        : (partnerCompleted ? '伴侣已打卡' : '待完成');

    return _BucketRowExpansionScope(
      itemId: item.id,
      listenable: expandedItemIdListenable,
      builder: (context, pillsExpanded) {
        final Color rawBorderColor = pillsExpanded
            ? theme.accent.withValues(alpha: theme.isLight ? 0.52 : 0.68)
            : theme.cardBorderColor;
        final Color borderColor = rawBorderColor.withValues(
          alpha: rawBorderColor.a * contentAlpha,
        );
        final double borderWidth = pillsExpanded ? 1.0 : theme.cardBorderWidth;
        final double padH = compact ? 12.0 : 15.0;
        final double padV = inGrid ? 8.0 : (compact ? 9.0 : 11.0);

        return RepaintBoundary(
          child: Padding(
            padding: EdgeInsets.only(bottom: inGrid ? 0.0 : 10.0),
            child: AnimatedContainer(
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              constraints: BoxConstraints(
                minHeight: inGrid ? 0.0 : (compact ? 62.0 : 68.0),
              ),
              padding: EdgeInsets.only(right: compact ? 8.0 : 10.0),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(17),
                color: cardBg,
                border: Border.all(
                  color: borderColor,
                  width: borderWidth,
                ),
                boxShadow: theme.opticalCardShadows(compact: true),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final double rowW =
                      constraints.hasBoundedWidth &&
                          constraints.maxWidth.isFinite
                      ? constraints.maxWidth
                      : 320.0;
                  final double pillsMaxW = (rowW * (compact ? 0.52 : 0.54))
                      .clamp(108.0, 236.0);

                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      Expanded(
                        child: Semantics(
                          button: true,
                          excludeSemantics: true,
                          label: '${item.title}，$statusLabel',
                          onLongPressHint: '更多操作',
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: onTap,
                            onLongPress: onLongPress,
                            child: Padding(
                              padding: EdgeInsets.fromLTRB(padH, padV, 8.0, padV),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minHeight: 44.0,
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: <Widget>[
                                    _BucketRingStatusBadge(
                                      completed: anyCompleted,
                                      hasPromise: hasPromise,
                                      theme: theme,
                                      contentAlpha: contentAlpha,
                                    ),
                                    SizedBox(width: compact ? 10.0 : 12.0),
                                    Expanded(
                                      child: MediaQuery.withClampedTextScaling(
                                        maxScaleFactor: 1.2,
                                        child: Text(
                                          item.title,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: ThemeTypography.bodyStyle(
                                            color: theme.textPrimary.withValues(
                                              alpha: contentAlpha,
                                            ),
                                            fontSize: compact ? 13.6 : 14.6,
                                            fontWeight: FontWeight.w500,
                                            height: 1.28,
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
                      StackedMetadataPills(
                        key: ValueKey<String>(
                          'bucket_row_metadata_pills_${item.id}',
                        ),
                        pills: pills,
                        expanded: pillsExpanded,
                        onToggle: onTogglePills,
                        theme: theme,
                        cardBackgroundColor: cardBg,
                        maxWidth: pillsMaxW,
                        compact: compact,
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 26dp 极简环形进度徽章（未完成 4 段轻断环 / 有约定暖金中心点 / 已完成玫瑰主色实心对勾章）。
class _BucketRingStatusBadge extends StatelessWidget {
  const _BucketRingStatusBadge({
    required this.completed,
    required this.hasPromise,
    required this.theme,
    this.contentAlpha = 1.0,
  });

  final bool completed;
  final bool hasPromise;
  final AdaptivePhotoTheme theme;
  final double contentAlpha;

  @override
  Widget build(BuildContext context) {
    if (completed) {
      return Container(
        width: 26,
        height: 26,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: theme.roseInk.withValues(alpha: contentAlpha),
        ),
        child: Icon(
          Icons.check_rounded,
          size: 15.5,
          color: theme.onRose.withValues(alpha: contentAlpha),
        ),
      );
    }

    final Color ringColor = hasPromise
        ? theme.warmGoldInk.withValues(
            alpha: (theme.isLight ? 0.85 : 0.92) * contentAlpha,
          )
        : theme.textSecondary.withValues(
            alpha: (theme.isLight ? 0.72 : 0.76) * contentAlpha,
          );

    return SizedBox(
      width: 26,
      height: 26,
      child: CustomPaint(
        painter: _RingSegmentsPainter(
          ringColor: ringColor,
          showCenterDot: hasPromise,
        ),
      ),
    );
  }
}

class _RingSegmentsPainter extends CustomPainter {
  const _RingSegmentsPainter({
    required this.ringColor,
    required this.showCenterDot,
  });

  final Color ringColor;
  final bool showCenterDot;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset center = Offset(size.width * 0.5, size.height * 0.5);
    final double radius = math.min(size.width, size.height) * 0.5 - 2.0;
    final Rect arcRect = Rect.fromCircle(center: center, radius: radius);
    final Paint stroke = Paint()
      ..color = ringColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.butt;

    const double sweep = 68.0 * math.pi / 180.0;
    const double step = 90.0 * math.pi / 180.0;
    const double startOffset = -79.0 * math.pi / 180.0;
    for (int i = 0; i < 4; i++) {
      canvas.drawArc(arcRect, startOffset + i * step, sweep, false, stroke);
    }

    if (showCenterDot) {
      canvas.drawCircle(
        center,
        3.6,
        Paint()
          ..color = ringColor
          ..style = PaintingStyle.fill,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RingSegmentsPainter oldDelegate) {
    return oldDelegate.ringColor != ringColor ||
        oldDelegate.showCenterDot != showCenterDot;
  }
}
