import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/couple_space_model.dart';
import '../models/time_capsule_model.dart';
import '../services/album_library_store.dart';
import '../services/background_import_coordinator.dart';
import '../services/charging_idle_clock_trigger.dart';
import '../services/guest_showcase_lock_controller.dart';
import '../services/import_triage_store.dart';
import '../services/import_report_history_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/media_import_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/offline_vision_service.dart';
import '../services/rituals_store.dart';
import '../services/smart_trip_cluster_service.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/couple_sync_protocol.dart';
import '../services/sync/lan_realtime_transport.dart';
import '../services/vault_service.dart';
import '../services/vault_store.dart';
import '../services/wax_envelope_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../utils/scoped_photo_visibility_notifier.dart';
import '../widgets/album_action_sheets.dart';
import '../widgets/category_manager_sheet.dart';
import '../widgets/couple_anniversary_sheet.dart';
import '../widgets/couple_presence_bouncy_pill.dart';
import '../widgets/create_album_sheet.dart';
import '../widgets/floating_import_progress_pill.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/gallery_settings_sheet.dart';
import '../widgets/v124/v124_import_triage_sheet.dart';
import '../widgets/glass_toast.dart';
import '../widgets/top_dynamic_status_slot.dart';
import '../widgets/keep_alive_tab_stage.dart';
import '../widgets/memory_search_sheet.dart';
import '../widgets/photo_zoom_route.dart';
import '../widgets/postcard_export_sheet.dart';
import '../widgets/smart_album_preview_sheet.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';
import '../widgets/theme_palette_sheet.dart';
import '../widgets/theme_transition_scope.dart';
import '../widgets/time_capsule_editor_sheet.dart';
import '../widgets/widget_studio_sheet.dart';
import 'album_page.dart';
import 'couple_co_manage_center_page.dart';
import 'couple_match_triage_page.dart';
import 'editorial_collage_studio_page.dart';
import 'footprint_and_annual_page.dart';
import 'home/desk_floating_nav_rail.dart';
import 'home/home_floating_dock.dart';
import 'home/home_header_bar.dart';
import 'home/home_memories_capsule.dart';
import 'home/home_moments_tab.dart';
import '../widgets/bounded_page_keep_alive.dart';
import 'home/home_paging_physics.dart';
import 'home/home_timeline_view.dart';
import 'home/home_types.dart';
import 'home/layouts/desk_home_view.dart';
import 'local_media_picker_page.dart';
import 'love_bucket_list_page.dart';
import 'love_milestones_page.dart';
import 'memory_player_page.dart';
import 'moments_theater_hub_page.dart';
import 'motion_moments_page.dart';
import 'photo_compare_page.dart';
import 'photo_viewer_page.dart';
import 'quick_triage_page.dart';
import 'tablet_clock_album_page.dart';
import 'time_capsules_page.dart';
import 'time_frame_camera_page.dart';
import 'today_capture_scan_page.dart';
import 'trash_bin_page.dart';
import 'vault_gate_page.dart';
import 'wax_envelope_unseal_page.dart';

part 'home/home_navigation.dart';
part 'home/home_selection.dart';
part 'home/home_layout.dart';
part 'home/home_import_recovery.dart';
part 'home/home_gallery.dart';
part 'home/home_tabs.dart';
part 'home/home_creation.dart';

/// V5 高定画廊双态主壳首页：
/// - 极简杂志刊头（含「相伴 X 天」纪念日、全局回忆搜索、主题氛围切换）
/// - 分类栏目支持点击 & 左右滑动丝滑切换，伴随指示条流淌、景深视差与流光背景插值三重联动动效
/// - 置顶全宽画报 + 横向精装 CardSwap 3D 叠牌画册宽卡
/// - 全部时光支持「全部 / 动态照片 / 静态照片 / 心动精选 / 有悄悄话」筛选与 2/3/4 列切换
class HomeShellPage extends StatefulWidget {
  const HomeShellPage({
    super.key,
    required this.libraryStore,
    required this.interactionStore,
    this.ritualsStore,
    this.coupleSpaceStore,
    this.coupleLibraryBridge,
    this.syncTransportFactories,
    this.launchIntentListenable,
    this.onConsumeLaunchIntent,
  });

  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final RitualsStore? ritualsStore;
  final CoupleSpaceStore? coupleSpaceStore;
  final CoupleLibraryBridge? coupleLibraryBridge;
  final Map<SyncTransportKind, CoupleSyncTransport Function()>?
  syncTransportFactories;
  final ValueListenable<Map<String, dynamic>?>? launchIntentListenable;
  final VoidCallback? onConsumeLaunchIntent;

  /// 生产环境统一同步通道连接回调构造器：
  /// 供主壳页面与回归测试共用同一份生产接线逻辑。
  static ({
    Future<bool> Function(String host, int port)? onConnectLan,
    Future<bool> Function(
      String host,
      int port,
      List<String> candidateHosts,
    )?
    onConnectLanWithCandidates,
  })
  buildCoupleSyncConnectionCallbacks({
    required CoupleSpaceStore store,
    required Map<SyncTransportKind, CoupleSyncTransport Function()>? factories,
  }) {
    return (
      onConnectLan: factories?[SyncTransportKind.lan] == null
          ? null
          : (host, port) async {
              if (!store.isPaired || store.isOutboundSyncBlocked) {
                return false;
              }
              // P2-3: 优先复用既有 LanRealtimeTransport，避免手动直连前销毁正在监听的端口。
              final active = store.activeTransport;
              final bool reusedActive = active is LanRealtimeTransport;
              final transport = reusedActive
                  ? active
                  : factories![SyncTransportKind.lan]!();
              final ok = await store.connectTransport(
                transport,
                configOverride: SyncTransportConfig(
                  spaceId: store.space.spaceId,
                  memberId: store.myMemberId,
                  deviceId: store.myDeviceId,
                  lanHost: host,
                  lanPort: port,
                  bandwidthPolicy: store.space.bandwidthPolicy,
                ),
              );
              if (!ok &&
                  !reusedActive &&
                  !identical(store.activeTransport, transport)) {
                unawaited(transport.dispose().catchError((Object _) {}));
              }
              return ok;
            },
      onConnectLanWithCandidates: factories?[SyncTransportKind.lan] == null
          ? null
          : (host, port, candidateHosts) async {
              if (!store.isPaired || store.isOutboundSyncBlocked) {
                return false;
              }
              final active = store.activeTransport;
              final bool reusedActive = active is LanRealtimeTransport;
              final transport = reusedActive
                  ? active
                  : factories![SyncTransportKind.lan]!();
              final ok = await store.connectTransport(
                transport,
                configOverride: SyncTransportConfig(
                  spaceId: store.space.spaceId,
                  memberId: store.myMemberId,
                  deviceId: store.myDeviceId,
                  lanHost: host,
                  lanPort: port,
                  lanCandidateHosts: candidateHosts,
                  bandwidthPolicy: store.space.bandwidthPolicy,
                ),
              );
              if (!ok &&
                  !reusedActive &&
                  !identical(store.activeTransport, transport)) {
                unawaited(transport.dispose().catchError((Object _) {}));
              }
              return ok;
            },
    );
  }

  @override
  State<HomeShellPage> createState() => _HomeShellPageState();
}

class _HomeShellPageState extends State<HomeShellPage>
    with WidgetsBindingObserver {
  final ScopedPhotoVisibilityNotifier _hiddenSourcePhotoId =
      ScopedPhotoVisibilityNotifier();
  final GlobalKey _tabStageKey = GlobalKey(debugLabel: 'home_tab_stage');
  final ValueNotifier<bool> _dockDimmed = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _plusMenuExpanded = ValueNotifier<bool>(false);
  final CouplePresencePillController _presencePillController =
      CouplePresencePillController();
  final ValueNotifier<int> _albumsScrollToTopSignal = ValueNotifier<int>(0);
  final ValueNotifier<int> _momentsScrollToTopSignal = ValueNotifier<int>(0);
  final ValueNotifier<int> _timelineScrollToTopSignal = ValueNotifier<int>(0);
  final ScrollController _timelineScrollController = ScrollController();

  HomeTab _activeTab = HomeTab.albums;
  TimelineFilter _timelineFilter = TimelineFilter.all;
  final ValueNotifier<TimelineFilter> _timelineFilterNotifier =
      ValueNotifier<TimelineFilter>(TimelineFilter.all);
  String _selectedCategory = '全部';
  final ValueNotifier<String> _selectedCategoryNotifier = ValueNotifier<String>(
    '全部',
  );
  String? _focusedAlbumId;
  final ValueNotifier<double> _categoryPageValue = ValueNotifier<double>(0.0);
  final ValueNotifier<int> _gridColumnsNotifier = ValueNotifier<int>(3);

  bool _isTimelineSelecting = false;
  bool _trashMutationBusy = false;
  bool _isVaultBusy = false;
  bool _importFlowBusy = false;
  bool _createAlbumBusy = false;
  bool _todayCaptureScanBusy = false;
  bool _quickCaptureBusy = false;
  bool _handlingDeepLink = false;
  bool _handlingLaunchIntent = false;
  bool _handlingEnvelopeUri = false;
  bool _dueCapsuleDialogOpen = false;
  bool _openingMomentsDayCapsule = false;
  bool _openingCoupleCenter = false;
  bool _openingAnniversaryHub = false;
  bool _milestonesPageOpen = false;
  bool _openingPhotoViewer = false;
  bool _openingCoViewFromPresence = false;
  bool _triageMutationBusy = false;
  bool _clockAlbumFlowBusy = false;
  late final ChargingIdleClockTrigger _chargingIdleClock;
  Route<void>? _automaticClockRoute;
  bool _homeIsResumed = true;
  final Set<String> _deferredDueCapsuleIds = <String>{};
  final Set<String> _selectedCompositeKeys = <String>{};

  RitualsStore? _ownedRitualsStore;
  CoupleSpaceStore? _ownedCoupleSpaceStore;
  Listenable? _boundCoViewStatusListenable;
  Timer? _dockRestoreTimer;
  Timer? _visionResumeTimer;
  Timer? _dueCapsuleTimer;
  Timer? _themeScheduleTimer;
  Brightness _currentPlatformBrightness = Brightness.light;
  String _lastThemeSyncSignature = '';
  bool _visionPausedForScroll = false;
  List<String> _syncedTabs = const <String>['全部'];
  late Listenable _shellBaseListenable;
  late Listenable _shellCombinedListenable;
  late Listenable _railCoupleListenable;
  late Listenable _coViewCoupleListenable;
  late Listenable _plusPopoverListenable;
  late final Listenable _dockStateListenable = Listenable.merge(<Listenable>[
    _dockDimmed,
    _plusMenuExpanded,
  ]);
  late final Listenable _popScopeListenable = Listenable.merge(<Listenable>[
    _plusMenuExpanded,
    _presencePillController,
  ]);

  void _rebuildShellListenables() {
    final activeCouple = _activeCoupleSpaceStore;
    // 顶层壳体严禁订阅全量 CoupleSpaceStore，避免双人同步心跳反复重建整棵首页树；
    // 双人在线态、顶栏胶囊、左轨与 1A 浮盘均通过 _railCoupleListenable 局部订阅。
    _shellBaseListenable = widget.libraryStore;
    _shellCombinedListenable = Listenable.merge(<Listenable>[
      widget.libraryStore,
      widget.interactionStore,
    ]);
    _railCoupleListenable = activeCouple != null
        ? Listenable.merge(<Listenable>[
            activeCouple.connectionStateListenable,
            activeCouple.syncProgressListenable,
          ])
        : _inertListenable;
    _coViewCoupleListenable = Listenable.merge(<Listenable>[
      ?activeCouple,
      TopDynamicStatusCoordinator.instance.activeKindListenable,
      GlassToast.isVisibleNotifier,
      BackgroundImportCoordinator.instance.stateListenable,
    ]);
    _plusPopoverListenable = Listenable.merge(<Listenable>[
      _plusMenuExpanded,
      _railCoupleListenable,
    ]);
    _boundCoViewStatusListenable?.removeListener(_syncTopCoViewInvite);
    _boundCoViewStatusListenable = _coViewCoupleListenable;
    _boundCoViewStatusListenable!.addListener(_syncTopCoViewInvite);
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _syncTopCoViewInvite();
        }
      });
    } else {
      _syncTopCoViewInvite();
    }
  }

  void _syncTopCoViewInvite() {
    final coupleStore = _activeCoupleSpaceStore;
    final coView = coupleStore?.coViewState;
    final bool hasInvite =
        coupleStore != null &&
        coupleStore.isPaired &&
        coView != null &&
        coView.isFollowing &&
        coView.activePhotoId.isNotEmpty &&
        coView.leaderDeviceId != coupleStore.myDeviceId;
    TopDynamicStatusCoordinator.instance.setCoViewInvitePending(hasInvite);
  }

  int _timelineCacheLibRev = -1;
  int _timelineCacheIntRev = -1;
  List<LibraryPhotoEntry>? _timelineCacheAllRef;
  final Map<TimelineFilter, List<LibraryPhotoEntry>> _timelineFilterCache =
      <TimelineFilter, List<LibraryPhotoEntry>>{};

  GalleryThemeId? _cachedMaterialThemeId;
  ThemeData? _cachedMaterialThemeData;

  ThemeData _materialThemeFor(AdaptivePhotoTheme theme) {
    final pack = theme.pack;
    if (_cachedMaterialThemeData != null && _cachedMaterialThemeId == pack.id) {
      return _cachedMaterialThemeData!;
    }
    _cachedMaterialThemeId = pack.id;
    _cachedMaterialThemeData = AppTheme.buildTheme(
      isLight: !pack.isDark,
      pack: pack,
    );
    return _cachedMaterialThemeData!;
  }

  RitualsStore get _effectiveRitualsStore {
    return widget.ritualsStore ?? (_ownedRitualsStore ??= RitualsStore());
  }

  CoupleSpaceStore? get _activeCoupleSpaceStore {
    return widget.coupleSpaceStore ?? _ownedCoupleSpaceStore;
  }

  CoupleSpaceStore get _effectiveCoupleSpaceStore {
    final external = widget.coupleSpaceStore;
    if (external != null) return external;
    final existing = _ownedCoupleSpaceStore;
    if (existing != null) return existing;
    final created = _createFallbackCoupleSpaceStore();
    _ownedCoupleSpaceStore = created;
    _rebuildShellListenables();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        setState(() {});
      }
    });
    unawaited(created.load().catchError((Object _) => false));
    return created;
  }

  CoupleSpaceStore _createFallbackCoupleSpaceStore() {
    final bool isTablet = AppWindowSpec.detectTabletFromDispatcher();
    return CoupleSpaceStore(
      initialFormFactor: isTablet
          ? DeviceFormFactor.tablet
          : DeviceFormFactor.phone,
      initialDeviceName: isTablet ? '我的平板' : '我的手机',
    );
  }

  Brightness _readPlatformBrightness() {
    return WidgetsBinding.instance.platformDispatcher.platformBrightness;
  }

  String _themeSyncSignature(AlbumLibraryStore store) {
    return '${store.galleryTheme.storageValue}|'
        '${store.themeScheduleMode.storageValue}|'
        '${store.dayThemeId.storageValue}|'
        '${store.nightThemeId.storageValue}|'
        '${store.dayStartMinutes}|'
        '${store.nightStartMinutes}';
  }

  void _syncThemeScheduleTimer() {
    _themeScheduleTimer?.cancel();
    _themeScheduleTimer = null;
    if (!mounted) return;
    final store = widget.libraryStore;
    if (store.themeScheduleMode != ThemeScheduleMode.schedule) {
      return;
    }
    if (store.dayStartMinutes == store.nightStartMinutes) {
      return;
    }
    final Duration untilNext = ThemeScheduleResolver.timeUntilNextBoundary(
      now: DateTime.now(),
      dayStartMinutes: store.dayStartMinutes,
      nightStartMinutes: store.nightStartMinutes,
    );
    final Duration delay = untilNext < const Duration(seconds: 1)
        ? const Duration(seconds: 1)
        : untilNext + const Duration(milliseconds: 500);
    _themeScheduleTimer = Timer(delay, () {
      _themeScheduleTimer = null;
      if (!mounted) return;
      widget.libraryStore.notifyThemeScheduleBoundaryChanged();
      setState(() {});
      _syncThemeScheduleTimer();
    });
  }

  @override
  void initState() {
    super.initState();
    if (widget.libraryStore.usesDetailedStorage) {
      unawaited(ImportReportHistoryStore.instance.load());
    }
    WidgetsBinding.instance.addObserver(this);
    _homeIsResumed = WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _chargingIdleClock = ChargingIdleClockTrigger(
      enabled: () => widget.libraryStore.clockChargingAutoEnabled,
      canEnter: _canEnterAutomaticClock,
      onEnter: _openAutomaticClock,
    )..setResumed(_homeIsResumed);
    _chargingIdleClock.start();
    _rebuildShellListenables();
    _currentPlatformBrightness = _readPlatformBrightness();
    widget.libraryStore.updatePlatformBrightness(
      _currentPlatformBrightness,
      notify: false,
    );
    _lastThemeSyncSignature = _themeSyncSignature(widget.libraryStore);
    _syncedTabs = _categoryTabs(widget.libraryStore);
    widget.libraryStore.addListener(_onLibraryStoreChanged);
    widget.launchIntentListenable?.addListener(_onPendingLaunchIntentChanged);
    _presencePillController.addListener(_onPresencePillExpandedChanged);
    _syncThemeScheduleTimer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_runStartupEntryChecks());
      _onPendingLaunchIntentChanged();
    });
  }

  void _onPresencePillExpandedChanged() {
    if (_presencePillController.isExpanded && _plusMenuExpanded.value) {
      _plusMenuExpanded.value = false;
    }
  }

  void _collapseTransientHomeOverlays() {
    _dismissPlusMenu();
    _presencePillController.collapse();
  }

  void _onPendingLaunchIntentChanged() {
    if (!mounted) return;
    final payload = widget.launchIntentListenable?.value;
    if (payload == null || payload.isEmpty) return;
    _collapseTransientHomeOverlays();
    widget.onConsumeLaunchIntent?.call();
    unawaited(_handleSystemLaunchIntent(payload));
  }

  Future<void> _handleSystemLaunchIntent(Map<String, dynamic> payload) async {
    if (!mounted || _handlingLaunchIntent) return;
    _handlingLaunchIntent = true;
    try {
      final type = (payload['type'] as String?)?.trim() ?? '';
      final theme = _resolveCurrentTheme(
        _filteredTimelineEntries(widget.libraryStore.allPhotoEntries()),
      );
      switch (type) {
        case 'share_images':
          final rawUris = payload['uris'];
          final uris = <String>[
            if (rawUris is List)
              for (final item in rawUris)
                if (item is String && item.trim().isNotEmpty) item.trim(),
          ];
          if (uris.isNotEmpty && mounted) {
            await _showShareReceiveAlbumPickerSheet(uris: uris, theme: theme);
          }
        case 'shortcut':
          final shortcut = (payload['shortcut'] as String?)?.trim() ?? '';
          await _dispatchAppShortcut(shortcut, theme);
        case 'widget_deeplink':
          await _dispatchDeepLinkMap(payload);
      }
    } catch (_) {
      // 忽略异常外部意图，确保主界面稳定。
    } finally {
      _handlingLaunchIntent = false;
    }
  }

  Future<void> _dispatchAppShortcut(
    String shortcut,
    AdaptivePhotoTheme theme,
  ) async {
    if (!mounted) return;
    switch (shortcut) {
      case 'quick_import':
        await _handleQuickImportFromTimeline(theme);
      case 'time_frame_camera':
        await openTimeFrameCameraPage(
          context,
          theme: theme,
          libraryStore: widget.libraryStore,
          initialTargetAlbumId: _resolvePreferredImportAlbumId(),
        );
      case 'private_vault':
        await _openVaultEntry(theme);
      case 'time_capsule':
        final coupleStore = _activeCoupleSpaceStore;
        final isPaired = coupleStore?.isPaired == true;
        final partnerName = coupleStore?.space.partner?.displayName;
        final created = await showTimeCapsuleEditorSheet(
          context,
          theme: theme,
          libraryStore: widget.libraryStore,
          ritualsStore: _effectiveRitualsStore,
          isPaired: isPaired,
          partnerName: partnerName,
        );
        if (mounted && created != null) {
          if (isPaired) {
            final deliveryStatus = await deliverTimeCapsuleToCoupleSpace(
              capsule: created,
              coupleSpaceStore: coupleStore,
              libraryStore: widget.libraryStore,
            );
            if (!mounted) return;
            final String trimmedPartner = partnerName?.trim() ?? '';
            final String recipientLabel =
                trimmedPartner.isNotEmpty ? trimmedPartner : '伴侣';
            final String toastMsg = switch (deliveryStatus) {
              CoupleCapsuleDeliveryStatus.deliveredLive =>
                '时光胶囊《${created.title}》已加密投递给$recipientLabel',
              CoupleCapsuleDeliveryStatus.queuedOffline =>
                '时光胶囊《${created.title}》已安全封存，连线后将自动送达给 Ta',
              CoupleCapsuleDeliveryStatus.failed =>
                '时光胶囊《${created.title}》已本地封存，远端加密投递暂未完成',
              CoupleCapsuleDeliveryStatus.localOnly =>
                '时光胶囊《${created.title}》已用火漆封存',
            };
            GlassToast.show(
              context,
              toastMsg,
              theme: theme,
              icon: deliveryStatus == CoupleCapsuleDeliveryStatus.failed
                  ? Icons.info_outline_rounded
                  : Icons.auto_awesome_rounded,
            );
          } else {
            GlassToast.show(
              context,
              '时光胶囊《${created.title}》已用火漆封存',
              theme: theme,
              icon: Icons.auto_awesome_rounded,
            );
          }
        }
    }
  }

  Future<void> _showShareReceiveAlbumPickerSheet({
    required List<String> uris,
    required AdaptivePhotoTheme theme,
  }) async {
    final store = widget.libraryStore;
    final albums = store.albums;
    final selectedId = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      sheetKey: const Key('share_receive_album_picker_sheet'),
      title: '收进哪本相册？',
      subtitle: '已收到来自系统分享的 ${uris.length} 张照片，选册后后台静默收入',
      maxHeightFactor: 0.72,
      builder: (sheetCtx) {
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (final album in albums) ...<Widget>[
                ListTile(
                  key: Key('share_target_album_${album.albumId}'),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  leading: Icon(
                    Icons.photo_album_outlined,
                    color: theme.accent,
                  ),
                  title: Text(
                    album.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  subtitle: Text(
                    '${album.photos.length} 帧 · ${album.category.isEmpty ? '默认分类' : album.category}',
                    style: ThemeTypography.monoMetaStyle(
                      color: theme.textSecondary,
                      fontSize: 11.2,
                    ),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: theme.textSecondary,
                  ),
                  onTap: () => Navigator.of(sheetCtx).pop(album.albumId),
                ),
                Divider(height: 1, color: theme.dividerColor),
              ],
              ListTile(
                key: const Key('share_target_create_album'),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 2,
                ),
                leading: Icon(
                  Icons.add_circle_outline_rounded,
                  color: theme.accent,
                ),
                title: Text(
                  '新建相册并收入',
                  style: ThemeTypography.bodyStyle(
                    color: theme.accent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('__create_new__'),
              ),
            ],
          ),
        );
      },
    );
    if (!mounted || selectedId == null) return;
    AlbumModel? targetAlbum;
    if (selectedId == '__create_new__') {
      targetAlbum = await showCreateOrEditAlbumSheet(
        context,
        libraryStore: store,
        theme: theme,
      );
    } else {
      targetAlbum = store.albumById(selectedId);
    }
    if (!mounted || targetAlbum == null || GuestShowcaseLockController.instance.locked) return;

    BackgroundImportCoordinator.instance.enqueueUriImport(
      uris: uris,
      targetAlbumId: targetAlbum.albumId,
      targetAlbumTitle: targetAlbum.title,
      spaceSaver: store.spaceSaverEnabled,
      libraryStore: store,
      onCompleted: (summary) async {
        try {
          await store.flushChanges();
        } catch (_) {
          // 后台落盘异常静默保留脏标待下次重试，不阻塞前台交互。
        }
        if (!mounted ||
            GuestShowcaseLockController.instance.locked ||
            summary.persistenceFailed ||
            store.albumById(summary.targetAlbumId) == null) {
          return;
        }
        if (summary.succeededCount > 0) {
          V3HapticsBridge.trigger('heart_bloom');
          GlassToast.show(
            context,
            '已后台收入 ${summary.succeededCount} 张分享照片至《${summary.targetAlbumTitle}》',
            theme: theme,
            icon: Icons.check_circle_outline_rounded,
          );
        }
      },
    );
    GlassToast.show(
      context,
      '正在后台收入 ${uris.length} 张照片至《${targetAlbum.title}》',
      theme: theme,
      icon: Icons.cloud_done_outlined,
    );
  }

  void _scrollActiveTabToTop(HomeTab tab) {
    if (!mounted) return;
    switch (tab) {
      case HomeTab.albums:
        _albumsScrollToTopSignal.value += 1;
      case HomeTab.moments:
        _momentsScrollToTopSignal.value += 1;
      case HomeTab.timeline:
        _timelineScrollToTopSignal.value += 1;
    }
  }

  Future<void> _runStartupEntryChecks({
    Duration dueCapsuleDelay = const Duration(milliseconds: 400),
  }) async {
    await _checkPendingDeepLink();
    if (!mounted) return;
    await _checkPendingEnvelopeUri();
    if (!mounted) return;
    _scheduleDueCapsuleAutoReveal(delay: dueCapsuleDelay);
  }

  void _scheduleDueCapsuleAutoReveal({
    Duration delay = const Duration(milliseconds: 400),
  }) {
    if (!mounted || _dueCapsuleDialogOpen) return;
    final rituals = widget.ritualsStore ?? _ownedRitualsStore;
    if (rituals == null) return;
    final due = rituals
        .dueSealedCapsules(DateTime.now())
        .where((c) => !_deferredDueCapsuleIds.contains(c.id))
        .toList(growable: false);
    if (due.isEmpty) return;
    _dueCapsuleTimer?.cancel();
    _dueCapsuleTimer = Timer(delay, () {
      _dueCapsuleTimer = null;
      unawaited(_checkAndRevealDueCapsule());
    });
  }

  Future<void> _checkAndRevealDueCapsule() async {
    if (!mounted || _dueCapsuleDialogOpen) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final rituals = widget.ritualsStore ?? _ownedRitualsStore;
    if (rituals == null) return;
    final due = rituals
        .dueSealedCapsules(DateTime.now())
        .where((c) => !_deferredDueCapsuleIds.contains(c.id))
        .toList(growable: false);
    if (due.isEmpty) return;

    final theme = _resolveCurrentTheme(
      _filteredTimelineEntries(widget.libraryStore.allPhotoEntries()),
    );
    final vaultStore = VaultScope.readMaybeOf(context);
    if (vaultStore != null &&
        vaultStore.isInitialized &&
        !vaultStore.isUnlocked &&
        vaultStore.screenSecureEnabled) {
      await _openVaultEntry(theme, popOnUnlock: true);
      if (!mounted || !vaultStore.isUnlocked) return;
    }

    final capsule = due.first;
    _deferredDueCapsuleIds.add(capsule.id);
    _dueCapsuleDialogOpen = true;
    try {
      _collapseTransientHomeOverlays();
      await openTimeCapsuleWithUnifiedReveal(
        context,
        capsule: capsule,
        ritualsStore: rituals,
        theme: theme,
        libraryStore: widget.libraryStore,
        coupleSpaceStore: _activeCoupleSpaceStore,
        coupleLibraryBridge: widget.coupleLibraryBridge,
        isReplay: false,
        onLater: () {
          _deferredDueCapsuleIds.add(capsule.id);
        },
      );
    } finally {
      _dueCapsuleDialogOpen = false;
    }
  }

  @override
  void didUpdateWidget(covariant HomeShellPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coupleSpaceStore != widget.coupleSpaceStore &&
        widget.coupleSpaceStore != null &&
        _ownedCoupleSpaceStore != null) {
      _ownedCoupleSpaceStore?.dispose();
      _ownedCoupleSpaceStore = null;
    }
    if (oldWidget.libraryStore != widget.libraryStore ||
        oldWidget.interactionStore != widget.interactionStore ||
        oldWidget.coupleSpaceStore != widget.coupleSpaceStore) {
      _rebuildShellListenables();
      _timelineFilterCache.clear();
      _timelineCacheLibRev = -1;
      _timelineCacheIntRev = -1;
      _timelineCacheAllRef = null;
    }
    if (oldWidget.libraryStore != widget.libraryStore) {
      oldWidget.libraryStore.removeListener(_onLibraryStoreChanged);
      _currentPlatformBrightness = _readPlatformBrightness();
      widget.libraryStore.updatePlatformBrightness(
        _currentPlatformBrightness,
        notify: false,
      );
      _lastThemeSyncSignature = _themeSyncSignature(widget.libraryStore);
      _syncedTabs = _categoryTabs(widget.libraryStore);
      widget.libraryStore.addListener(_onLibraryStoreChanged);
      _chargingIdleClock.update();
      _syncThemeScheduleTimer();
    }
    if (oldWidget.ritualsStore != widget.ritualsStore &&
        widget.ritualsStore != null &&
        _ownedRitualsStore != null) {
      _ownedRitualsStore?.dispose();
      _ownedRitualsStore = null;
    }
    if (!identical(
      oldWidget.launchIntentListenable,
      widget.launchIntentListenable,
    )) {
      oldWidget.launchIntentListenable?.removeListener(
        _onPendingLaunchIntentChanged,
      );
      widget.launchIntentListenable?.addListener(_onPendingLaunchIntentChanged);
    }
  }

  @override
  void didChangePlatformBrightness() {
    final next = _readPlatformBrightness();
    if (next == _currentPlatformBrightness) return;
    _currentPlatformBrightness = next;
    final store = widget.libraryStore;
    store.updatePlatformBrightness(next, notify: true);
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _homeIsResumed = state == AppLifecycleState.resumed;
    _chargingIdleClock.setResumed(_homeIsResumed);
    if (state != AppLifecycleState.resumed) {
      _closeAutomaticClock();
      _collapseTransientHomeOverlays();
      return;
    }
    final next = _readPlatformBrightness();
    final store = widget.libraryStore;
    final before = store.effectiveGalleryTheme(
      platformBrightness: _currentPlatformBrightness,
    );
    final brightnessChanged = next != _currentPlatformBrightness;
    _currentPlatformBrightness = next;
    store.updatePlatformBrightness(next, notify: brightnessChanged);
    final after = store.effectiveGalleryTheme(platformBrightness: next);
    if (store.themeScheduleMode == ThemeScheduleMode.schedule &&
        before != after) {
      store.notifyThemeScheduleBoundaryChanged();
    }
    _syncThemeScheduleTimer();
    if (mounted &&
        (brightnessChanged ||
            before != after ||
            store.themeScheduleMode == ThemeScheduleMode.schedule)) {
      setState(() {});
    }
    unawaited(
      _runStartupEntryChecks(
        dueCapsuleDelay: const Duration(milliseconds: 300),
      ),
    );
  }

  void _onLibraryStoreChanged() {
    if (!mounted) return;
    _chargingIdleClock.update();
    final nextThemeSig = _themeSyncSignature(widget.libraryStore);
    if (nextThemeSig != _lastThemeSyncSignature) {
      _lastThemeSyncSignature = nextThemeSig;
      _syncThemeScheduleTimer();
    }
    final tabs = _categoryTabs(widget.libraryStore);
    if (!listEquals(tabs, _syncedTabs)) {
      _syncedTabs = tabs;
      final renamed = widget.libraryStore.lastRenamedCategory;
      if (renamed != null &&
          _selectedCategory == renamed.oldName &&
          tabs.contains(renamed.newName)) {
        _selectedCategory = renamed.newName;
        _selectedCategoryNotifier.value = renamed.newName;
      }
      if (!tabs.contains(_selectedCategory)) {
        _selectedCategory = '全部';
        _selectedCategoryNotifier.value = '全部';
        _categoryPageValue.value = 0.0;
      } else {
        final nextIdx = tabs.indexOf(_selectedCategory);
        if (nextIdx >= 0) {
          _categoryPageValue.value = nextIdx.toDouble();
        }
      }
    }
  }

  @override
  void dispose() {
    _chargingIdleClock.dispose();
    WidgetsBinding.instance.removeObserver(this);
    widget.libraryStore.removeListener(_onLibraryStoreChanged);
    widget.launchIntentListenable?.removeListener(
      _onPendingLaunchIntentChanged,
    );
    _presencePillController.removeListener(_onPresencePillExpandedChanged);
    _boundCoViewStatusListenable?.removeListener(_syncTopCoViewInvite);
    _boundCoViewStatusListenable = null;
    TopDynamicStatusCoordinator.instance.setCoViewInvitePending(false);
    _dockRestoreTimer?.cancel();
    _visionResumeTimer?.cancel();
    _dueCapsuleTimer?.cancel();
    _themeScheduleTimer?.cancel();
    _themeScheduleTimer = null;
    if (_visionPausedForScroll) {
      _visionPausedForScroll = false;
      unawaited(OfflineVisionService.instance.resume());
    }
    _albumsScrollToTopSignal.dispose();
    _momentsScrollToTopSignal.dispose();
    _timelineScrollToTopSignal.dispose();
    _timelineScrollController.dispose();
    _timelineFilterNotifier.dispose();
    _selectedCategoryNotifier.dispose();
    _categoryPageValue.dispose();
    _gridColumnsNotifier.dispose();
    if (!BackgroundImportCoordinator.instance.hasActiveOrQueuedWork) {
      BackgroundImportCoordinator.instance.dismissBanner();
    }
    _hiddenSourcePhotoId.dispose();
    _dockDimmed.dispose();
    _plusMenuExpanded.dispose();
    _presencePillController.dispose();
    _ownedRitualsStore?.dispose();
    _ownedRitualsStore = null;
    _ownedCoupleSpaceStore?.dispose();
    _ownedCoupleSpaceStore = null;
    super.dispose();
  }

  static final ValueNotifier<int> _inertListenable = ValueNotifier<int>(0);

  void _applyState(VoidCallback action) => setState(action);

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (_) => _chargingIdleClock.reset(),
    onPointerMove: (_) => _chargingIdleClock.reset(),
    child: _buildShell(context),
  );
}
