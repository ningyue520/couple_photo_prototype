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
import '../widgets/glass_toast.dart';
import '../widgets/top_dynamic_status_slot.dart';
import '../widgets/keep_alive_tab_stage.dart';
import '../widgets/memory_search_sheet.dart';
import '../widgets/photo_zoom_route.dart';
import '../widgets/smart_album_suggestion_card.dart';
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
  /// 集中收敛撤权门控、LAN 复用、WebDAV 重授权令牌校验与失败自动 dispose，
  /// 供主壳页面与回归测试共用同一份生产接线逻辑。
  static ({
    Future<bool> Function(String host, int port)? onConnectLan,
    Future<bool> Function(
      String host,
      int port,
      List<String> candidateHosts,
    )?
    onConnectLanWithCandidates,
    Future<bool> Function(SyncTransportConfig config)? onConnectWebDav,
    Future<bool> Function(SyncTransportConfig config)? onConnectCloud,
    CoupleSyncTransport Function()? webDavTransportFactory,
    CoupleSyncTransport Function()? cloudTransportFactory,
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
      onConnectWebDav: factories?[SyncTransportKind.webdav] == null
          ? null
          : (config) async {
              if (!store.isPaired || store.isOutboundSyncBlocked) {
                return false;
              }
              final Object? rawToken =
                  config.extra[CoupleSpaceStore.webDavReauthTokenExtraKey];
              if (rawToken is int && !store.isWebDavReauthActive(rawToken)) {
                return false;
              }
              final transport = factories![SyncTransportKind.webdav]!();
              final ok = await store.connectTransport(
                transport,
                configOverride: config,
              );
              if (!ok && !identical(store.activeTransport, transport)) {
                unawaited(transport.dispose().catchError((Object _) {}));
              }
              return ok;
            },
      webDavTransportFactory: factories?[SyncTransportKind.webdav],
      cloudTransportFactory: factories?[SyncTransportKind.cloud],
      onConnectCloud: factories?[SyncTransportKind.cloud] == null
          ? null
          : (config) async {
              if (!store.canVerifyCloudAuthorization) {
                return false;
              }
              final transport = factories![SyncTransportKind.cloud]!();
              final ok = await store.connectTransport(
                transport,
                configOverride: config,
              );
              if (!ok && !identical(store.activeTransport, transport)) {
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
  final ScrollController _timelineScrollController = ScrollController();

  HomeTab _activeTab = HomeTab.albums;
  TimelineFilter _timelineFilter = TimelineFilter.all;
  String _selectedCategory = '全部';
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
    WidgetsBinding.instance.addObserver(this);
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
    if (!mounted || targetAlbum == null) return;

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
        if (!mounted) return;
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
        if (_timelineScrollController.hasClients &&
            _timelineScrollController.offset > 1.0) {
          if (AppMotion.reduceMotionOf(context)) {
            _timelineScrollController.jumpTo(0.0);
          } else {
            unawaited(
              _timelineScrollController.animateTo(
                0.0,
                duration: AppMotion.cardSwap,
                curve: AppMotion.swapCurve,
              ),
            );
          }
        }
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
    if (state != AppLifecycleState.resumed) {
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
      }
      if (!tabs.contains(_selectedCategory)) {
        _selectedCategory = '全部';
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
    _timelineScrollController.dispose();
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

  List<String> _categoryTabs(AlbumLibraryStore store) =>
      <String>['全部', ...store.categories];

  void _handleScrollDelta(double delta, double pixels) {
    if (delta.abs() > 26 && OfflineVisionService.instance.isRunning) {
      if (!_visionPausedForScroll) {
        _visionPausedForScroll = true;
        unawaited(OfflineVisionService.instance.pause());
      }
      _visionResumeTimer?.cancel();
      _visionResumeTimer = Timer(const Duration(milliseconds: 800), () {
        _visionResumeTimer = null;
        if (!mounted || !_visionPausedForScroll) return;
        _visionPausedForScroll = false;
        unawaited(OfflineVisionService.instance.resume());
      });
    }
    if (delta > 6 && pixels > 40) {
      if (!_plusMenuExpanded.value && !_dockDimmed.value && mounted) {
        _dockDimmed.value = true;
      }
      if (!_plusMenuExpanded.value) {
        _scheduleDockRestore();
      }
    } else if (delta < -6) {
      if (_dockDimmed.value && mounted) {
        _dockDimmed.value = false;
      }
      _dockRestoreTimer?.cancel();
    } else if (_dockDimmed.value) {
      _scheduleDockRestore();
    }
  }

  void _scheduleDockRestore() {
    _dockRestoreTimer?.cancel();
    _dockRestoreTimer = Timer(const Duration(milliseconds: 280), () {
      if (mounted && _dockDimmed.value) {
        _dockDimmed.value = false;
      }
    });
  }

  void _selectCategoryTab(String category) {
    final tabs = _categoryTabs(widget.libraryStore);
    final idx = tabs.indexOf(category);
    if (idx < 0) return;

    if (_selectedCategory != category) {
      setState(() => _selectedCategory = category);
    }
  }

  String _compositeKey(LibraryPhotoEntry entry) =>
      '${entry.album.albumId}::${entry.photo.id}';

  GalleryThemeId _effectiveThemeId(AlbumLibraryStore store) {
    return store.effectiveGalleryTheme(
      platformBrightness: _currentPlatformBrightness,
    );
  }

  AdaptivePhotoTheme _resolveThemeForCategory(
    String category,
    ThemeAtmosphere atmosphere,
  ) {
    final store = widget.libraryStore;
    final themeId = _effectiveThemeId(store);
    final ambient = store.ambientTintEnabled;
    final list = store.albumsForCategory(category);
    for (final album in list) {
      if (album.coverPhotoOrNull != null) {
        return AdaptivePhotoTheme.fromAlbumWithPack(
          album,
          themeId: themeId,
          ambientTintEnabled: ambient,
        );
      }
    }
    for (final album in store.albums) {
      if (album.coverPhotoOrNull != null) {
        return AdaptivePhotoTheme.fromAlbumWithPack(
          album,
          themeId: themeId,
          ambientTintEnabled: ambient,
        );
      }
    }
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: themeId,
      ambientTintEnabled: false,
    );
  }

  AdaptivePhotoTheme _resolveCurrentTheme(
    List<LibraryPhotoEntry> filteredEntries, {
    double? categoryPage,
  }) {
    final store = widget.libraryStore;
    final atmosphere = store.themeAtmosphere;
    final themeId = _effectiveThemeId(store);
    final ambient = store.ambientTintEnabled;

    if (_activeTab == HomeTab.albums) {
      final tabs = _categoryTabs(store);
      if (tabs.isEmpty) {
        return AdaptivePhotoTheme.fromGalleryTheme(
          themeId: themeId,
          ambientTintEnabled: false,
        );
      }
      final maxIdx = (tabs.length - 1).toDouble();
      final double fallbackIdx = tabs.indexOf(_selectedCategory).clamp(0, tabs.length - 1).toDouble();
      final pos = (categoryPage ?? fallbackIdx).clamp(0.0, maxIdx);
      final idxA = pos.floor();
      final idxB = pos.ceil().clamp(0, tabs.length - 1);
      final t = pos - idxA;
      final themeA = _resolveThemeForCategory(tabs[idxA], atmosphere);
      if (idxA == idxB || t <= 0.001) {
        return themeA;
      }
      final themeB = _resolveThemeForCategory(tabs[idxB], atmosphere);
      return AdaptivePhotoTheme.lerp(themeA, themeB, t);
    }

    if (filteredEntries.isNotEmpty) {
      return AdaptivePhotoTheme.fromGalleryTheme(
        themeId: themeId,
        photo: filteredEntries.first.photo,
        ambientTintEnabled: ambient,
      );
    }
    final all = store.allPhotoEntries();
    if (all.isNotEmpty) {
      return AdaptivePhotoTheme.fromGalleryTheme(
        themeId: themeId,
        photo: all.first.photo,
        ambientTintEnabled: ambient,
      );
    }
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: themeId,
      ambientTintEnabled: false,
    );
  }

  List<LibraryPhotoEntry> _filteredTimelineEntries(
    List<LibraryPhotoEntry> all, {
    TimelineFilter? filterOverride,
  }) {
    final activeFilter = filterOverride ?? _timelineFilter;
    final int libRev = widget.libraryStore.libraryRevision;
    final int intRev = widget.interactionStore.interactionRevision;
    if (libRev != _timelineCacheLibRev || !identical(all, _timelineCacheAllRef)) {
      _timelineFilterCache.clear();
      _timelineCacheLibRev = libRev;
      _timelineCacheIntRev = intRev;
      _timelineCacheAllRef = all;
    } else if (intRev != _timelineCacheIntRev) {
      _timelineFilterCache.remove(TimelineFilter.hearts);
      _timelineFilterCache.remove(TimelineFilter.whispers);
      _timelineCacheIntRev = intRev;
    }

    final cached = _timelineFilterCache[activeFilter];
    if (cached != null) return cached;

    final List<LibraryPhotoEntry> computed;
    switch (activeFilter) {
      case TimelineFilter.all:
        computed = all;
      case TimelineFilter.coupleTogether:
        computed = List<LibraryPhotoEntry>.unmodifiable(
          widget.libraryStore.publicCouplePhotos(),
        );
      case TimelineFilter.motion:
        computed = List<LibraryPhotoEntry>.unmodifiable(
          all.where((entry) => entry.photo.isMotion),
        );
      case TimelineFilter.still:
        computed = List<LibraryPhotoEntry>.unmodifiable(
          all.where((entry) => !entry.photo.isMotion),
        );
      case TimelineFilter.hearts:
        final liked = all.where((entry) {
          final total = entry.photo.initialHearts +
              widget.interactionStore.extraHeartsFor(entry.photo.id);
          return total >= 2;
        });
        // 仅展示手动点过心（总心动 >= 2）的照片；暂无时保持空态可预期
        computed = List<LibraryPhotoEntry>.unmodifiable(liked);
      case TimelineFilter.whispers:
        computed = List<LibraryPhotoEntry>.unmodifiable(
          all.where(
            (entry) => widget.interactionStore.whispersFor(entry.photo).isNotEmpty,
          ),
        );
    }
    _timelineFilterCache[activeFilter] = computed;
    return computed;
  }

  void _openThemePaletteSheet(AdaptivePhotoTheme theme) {
    _collapseTransientHomeOverlays();
    showThemePaletteSheet(
      context,
      libraryStore: widget.libraryStore,
      theme: theme,
    );
  }

  void _openSearchSheet(AdaptivePhotoTheme theme) {
    _collapseTransientHomeOverlays();
    showMemorySearchSheet(
      context,
      libraryStore: widget.libraryStore,
      interactionStore: widget.interactionStore,
      theme: theme,
      onOpenAlbum: _openAlbum,
      onOpenPhoto: (entries, index) {
        _openPhotoEntriesViewer(entries, index, resolveRect: null);
      },
      onOpenMotionMoments: _openMotionMoments,
    );
  }

  Future<void> _openAlbum(AlbumModel album) async {
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => AlbumPage(
          albumId: album.albumId,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          coupleSpaceStore: _activeCoupleSpaceStore,
          coupleLibraryBridge: widget.coupleLibraryBridge,
          onManageCoupleSpace: () {
            if (!mounted) return;
            final theme = AdaptivePhotoTheme.fromGalleryTheme(
              themeId: _effectiveThemeId(widget.libraryStore),
              ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
            );
            unawaited(_openCoupleSpaceHub(theme));
          },
        ),
      ),
    );
  }

  Future<void> _openMotionMoments() async {
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => MotionMomentsPage(
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          coupleSpaceStore: _activeCoupleSpaceStore,
        ),
      ),
    );
  }

  Future<void> _openTrashBin() async {
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => TrashBinPage(
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
        ),
      ),
    );
  }

  Future<void> _openTabletClockAlbum(AdaptivePhotoTheme theme) async {
    if (_clockAlbumFlowBusy || !mounted) return;
    _clockAlbumFlowBusy = true;
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    try {
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          enableSwipeBack: false,
          builder: (_) => TabletClockAlbumPage(
            libraryStore: widget.libraryStore,
            interactionStore: widget.interactionStore,
            theme: theme,
            coupleSpaceStore: _activeCoupleSpaceStore,
            coupleLibraryBridge: widget.coupleLibraryBridge,
          ),
        ),
      );
    } finally {
      _clockAlbumFlowBusy = false;
    }
  }

  Future<void> _openVaultEntry(
    AdaptivePhotoTheme theme, {
    bool popOnUnlock = false,
  }) async {
    _collapseTransientHomeOverlays();
    final vaultStore = VaultScope.readMaybeOf(context);
    await Navigator.of(context).push<bool>(
      GalleryPageRoute<bool>(
        builder: (_) => VaultGatePage(
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          vaultStore: vaultStore,
          popOnUnlock: popOnUnlock,
        ),
      ),
    );
  }

  Future<void> _openQuickTriageForAlbum(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    _collapseTransientHomeOverlays();
    if (album.photos.isEmpty) {
      GlassToast.show(
        context,
        '请先往这本相册里添加照片哦',
        theme: theme,
        icon: Icons.photo_library_outlined,
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    final result = await Navigator.of(context).push<QuickTriageResult?>(
      GalleryPageRoute<QuickTriageResult?>(
        builder: (_) => QuickTriagePage(
          albumId: album.albumId,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
        ),
      ),
    );
    if (!mounted || result == null || !result.hasDeletedBatch) return;
    _showSoftDeleteUndoSnackBar(
      message: '已将 ${result.deletedCount} 张照片移入最近删除（保留 30 天）',
      batchId: result.deletedBatchId!,
      theme: theme,
    );
  }

  String _describeTrashFailure(
    Object error, {
    required String fallback,
  }) {
    if (error is AlbumDeletionException) {
      final cause = error.cause;
      if (cause is PlatformException) {
        return DiagnosticLogService.describeStructuredError(cause.code);
      }
      if (cause is StorageFreezeException) {
        final msg = cause.message.trim();
        if (msg.isNotEmpty) return msg;
      }
    } else if (error is PlatformException) {
      return DiagnosticLogService.describeStructuredError(error.code);
    } else if (error is StorageFreezeException) {
      final msg = error.message.trim();
      if (msg.isNotEmpty) return msg;
    }
    final persistCode = widget.libraryStore.lastPersistenceErrorNotifier.value;
    if (persistCode != null && persistCode.trim().isNotEmpty) {
      return DiagnosticLogService.describeStructuredError(persistCode);
    }
    return fallback;
  }

  void _showSoftDeleteUndoSnackBar({
    required String message,
    required String batchId,
    required AdaptivePhotoTheme theme,
    String? undoSuccessMessage,
  }) {
    if (!mounted) return;
    var undoRunning = false;
    GlassToast.show(
      context,
      message,
      theme: theme,
      icon: Icons.delete_outline_rounded,
      duration: const Duration(seconds: 5),
      toastKey: const Key('trash_undo_snackbar'),
      actionKey: const Key('trash_undo_action_btn'),
      actionLabel: '撤销',
      onAction: () {
        if (undoRunning) return;
        undoRunning = true;
        unawaited(
          () async {
            try {
              final restored = await widget.libraryStore.restoreTrashBatch(
                batchId,
              );
              if (!mounted) return;
              if (restored > 0) {
                V3HapticsBridge.trigger('heart_bloom');
                GlassToast.show(
                  context,
                  undoSuccessMessage ?? '已撤销删除，恢复 $restored 张照片',
                  theme: theme,
                  icon: Icons.restore_rounded,
                );
              } else {
                GlassToast.show(
                  context,
                  '该项目已恢复或不在回收站中',
                  theme: theme,
                  icon: Icons.info_outline_rounded,
                );
              }
            } catch (error) {
              if (!mounted) return;
              final reason = _describeTrashFailure(
                error,
                fallback: '撤销恢复失败，请稍后重试或前往最近删除恢复',
              );
              GlassToast.show(
                context,
                reason.contains('恢复')
                    ? reason
                    : '撤销恢复失败（$reason），请稍后重试或前往最近删除恢复',
                theme: theme,
                icon: Icons.error_outline_rounded,
              );
            } finally {
              undoRunning = false;
            }
          }(),
        );
      },
    );
  }

  bool get _isCouplePaired => _activeCoupleSpaceStore?.isPaired == true;

  String? get _pairedSelfDisplayName {
    if (!_isCouplePaired) return null;
    final name = _activeCoupleSpaceStore?.space.me?.displayName.trim();
    return (name != null && name.isNotEmpty) ? name : null;
  }

  String? get _pairedPartnerDisplayName {
    if (!_isCouplePaired) return null;
    final name = _activeCoupleSpaceStore?.space.partner?.displayName.trim();
    return (name != null && name.isNotEmpty) ? name : null;
  }

  String _resolveDisplayProfileLabel(AlbumLibraryStore store) {
    final bool isPaired = _isCouplePaired;
    return store.displayProfileLabel(
      isPaired: isPaired,
      selfNameOverride: isPaired ? _pairedSelfDisplayName : null,
      partnerNameOverride: isPaired ? _pairedPartnerDisplayName : null,
    );
  }

  Future<void> _openCoupleAnniversaryHub(
    AdaptivePhotoTheme theme, {
    required CoupleHubTab initialTab,
    bool openedFromMilestones = false,
  }) async {
    if (!mounted || _openingAnniversaryHub) return;
    _collapseTransientHomeOverlays();
    _openingAnniversaryHub = true;
    try {
      final coupleStore = _activeCoupleSpaceStore;
      final bool isPaired = coupleStore?.isPaired == true;
      final bool disallowPushMilestones =
          openedFromMilestones || _milestonesPageOpen;
      await showCoupleAnniversarySheet(
        context,
        libraryStore: widget.libraryStore,
        theme: theme,
        initialTab: initialTab,
        ritualsStore: _effectiveRitualsStore,
        isPaired: isPaired,
        pairedSelfName: isPaired ? _pairedSelfDisplayName : null,
        pairedPartnerName: isPaired ? _pairedPartnerDisplayName : null,
        onOpenCoupleSpace: () => _openCoupleSpaceHub(theme),
        onOpenMilestones: disallowPushMilestones
            ? () {}
            : () => unawaited(_openMilestones()),
        onProfileSaved: (selfName, partnerName) {
          final activeStore = _activeCoupleSpaceStore;
          if (activeStore == null || !activeStore.isPaired) return;
          if (selfName.trim().isNotEmpty) {
            activeStore.updateMyDisplayName(selfName);
          }
          if (partnerName != null && partnerName.trim().isNotEmpty) {
            activeStore.updatePartnerDisplayNameLocal(partnerName);
          }
        },
      );
    } finally {
      _openingAnniversaryHub = false;
    }
  }

  LibraryPhotoEntry? _findPhotoEntryById(
    String photoId, {
    String? preferredAlbumId,
  }) {
    final cleanId = photoId.trim();
    if (cleanId.isEmpty) return null;
    final coupleStore = _activeCoupleSpaceStore;
    final String canonicalId =
        coupleStore?.mergeEngine.resolveCanonicalPhotoId(cleanId) ?? cleanId;
    final Set<String> candidateIds = <String>{cleanId, canonicalId};

    if (preferredAlbumId != null && preferredAlbumId.trim().isNotEmpty) {
      final preferredAlbum = widget.libraryStore.albumById(
        preferredAlbumId.trim(),
      );
      if (preferredAlbum != null) {
        for (final photo in preferredAlbum.photos) {
          final photoCanonical =
              coupleStore?.mergeEngine.resolveCanonicalPhotoId(photo.id) ??
              photo.id;
          if (candidateIds.contains(photo.id) ||
              candidateIds.contains(photoCanonical)) {
            return LibraryPhotoEntry(album: preferredAlbum, photo: photo);
          }
        }
      }
    }

    for (final entry in widget.libraryStore.allPhotoEntries()) {
      final photoCanonical =
          coupleStore?.mergeEngine.resolveCanonicalPhotoId(entry.photo.id) ??
          entry.photo.id;
      if (candidateIds.contains(entry.photo.id) ||
          candidateIds.contains(photoCanonical)) {
        return entry;
      }
    }
    return null;
  }

  Widget _buildCouplePhotoImage(
    BuildContext context,
    String photoId,
    AdaptivePhotoTheme theme, {
    required PhotoDecodeTier tier,
    double? logicalWidth,
  }) {
    final entry = _findPhotoEntryById(photoId);
    if (entry == null) {
      return ColoredBox(
        color: theme.surfaceSecondary,
        child: Center(
          child: Icon(
            Icons.photo_outlined,
            size: tier == PhotoDecodeTier.microGrid ? 18 : 28,
            color: theme.textSecondary.withValues(alpha: 0.72),
          ),
        ),
      );
    }
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final double width =
        logicalWidth ??
        (tier == PhotoDecodeTier.microGrid
            ? 96.0
            : MediaQuery.sizeOf(context).width * 0.72);
    return Image(
      image: PhotoImageProviders.stillForTier(
        entry.photo.assetPath,
        tier: tier,
        logicalScreenWidth: width,
        devicePixelRatio: dpr,
        isAnimated: entry.photo.isAnimatedImage,
        sha256: entry.photo.sha256,
      ),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => ColoredBox(
        color: theme.surfaceSecondary,
        child: Center(
          child: Icon(
            Icons.broken_image_outlined,
            size: tier == PhotoDecodeTier.microGrid ? 18 : 26,
            color: theme.textSecondary.withValues(alpha: 0.72),
          ),
        ),
      ),
    );
  }

  bool _isPhotoInTrash(String photoId) {
    final cleanId = photoId.trim();
    if (cleanId.isEmpty) return false;
    final coupleStore = _activeCoupleSpaceStore;
    final String canonicalId =
        coupleStore?.mergeEngine.resolveCanonicalPhotoId(cleanId) ?? cleanId;
    final Set<String> candidateIds = <String>{cleanId, canonicalId};
    for (final trashItem in widget.libraryStore.trashItems) {
      for (final photo in trashItem.allPhotos) {
        final photoCanonical =
            coupleStore?.mergeEngine.resolveCanonicalPhotoId(photo.id) ??
            photo.id;
        if (candidateIds.contains(photo.id) ||
            candidateIds.contains(photoCanonical)) {
          return true;
        }
      }
    }
    return false;
  }

  Future<void> _openPhotoById(
    String photoId,
    AdaptivePhotoTheme theme, {
    bool initialCoViewing = false,
    String? preferredAlbumId,
  }) async {
    if (!mounted || _openingPhotoViewer) return;
    _openingPhotoViewer = true;
    try {
      final entry = _findPhotoEntryById(
        photoId,
        preferredAlbumId: preferredAlbumId,
      );
      if (entry != null) {
        final album =
            widget.libraryStore.albumById(entry.album.albumId) ?? entry.album;
        final albumEntries = album.photos
            .map((photo) => LibraryPhotoEntry(album: album, photo: photo))
            .toList(growable: false);
        final idx = albumEntries.indexWhere(
          (e) => e.photo.id == entry.photo.id,
        );
        if (albumEntries.isNotEmpty) {
          await _openPhotoEntriesViewer(
            albumEntries,
            idx >= 0 ? idx : 0,
            resolveRect: null,
            initialCoViewing: initialCoViewing,
          );
          return;
        }
      }
      // 同屏共看模式下找不到目标照片时，严禁静默打开相册第 0 张反向劫持伴侣视角！
      if (initialCoViewing) {
        final bool inTrash = _isPhotoInTrash(photoId);
        if (mounted) {
          GlassToast.show(
            context,
            inTrash
                ? '该照片已移入回收站，暂无法同屏共看'
                : '该照片尚未同步到本机，稍候同步完成后再试',
            theme: theme,
            icon: inTrash ? Icons.delete_outline_rounded : Icons.sync_rounded,
          );
        }
        return;
      }
      if (preferredAlbumId != null && preferredAlbumId.trim().isNotEmpty) {
        final album = widget.libraryStore.albumById(preferredAlbumId.trim());
        if (album != null) {
          if (album.photos.isNotEmpty) {
            final albumEntries = album.photos
                .map((photo) => LibraryPhotoEntry(album: album, photo: photo))
                .toList(growable: false);
            await _openPhotoEntriesViewer(
              albumEntries,
              0,
              resolveRect: null,
              initialCoViewing: false,
            );
            return;
          }
          await _openAlbum(album);
          return;
        }
      }
      if (mounted) {
        GlassToast.show(
          context,
          '这张照片正在同步到本地，稍候片刻即可一起翻看',
          theme: theme,
          icon: Icons.sync_rounded,
        );
      }
    } finally {
      _openingPhotoViewer = false;
    }
  }

  Future<void> _joinPartnerCoView(
    CoViewState coView,
    AdaptivePhotoTheme theme,
  ) async {
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    await _openPhotoById(
      coView.activePhotoId,
      theme,
      initialCoViewing: true,
      preferredAlbumId: coView.activeAlbumId,
    );
  }

  Future<MatchTriageAlbumCreateResult> _createMatchedAlbumFromTriage(
    List<String> photoIds, {
    String? sourceAlbumTitle,
  }) async {
    if (_triageMutationBusy) {
      return const MatchTriageAlbumCreateResult(
        savedCount: 0,
        errorMessage: '正在处理上一项操作，请稍候重试',
      );
    }
    _triageMutationBusy = true;
    try {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final selectedPhotos = <PhotoItem>[];
      final seenPaths = <String>{};
      for (int i = 0; i < photoIds.length; i++) {
        final entry = _findPhotoEntryById(photoIds[i]);
        if (entry == null) continue;
        if (!seenPaths.add(entry.photo.assetPath)) continue;
        selectedPhotos.add(
          entry.photo.copyWith(id: '${entry.photo.id}_match_${nowMs}_$i'),
        );
      }
      if (selectedPhotos.isEmpty) {
        return const MatchTriageAlbumCreateResult(
          savedCount: 0,
          errorMessage: '未找到可保存的本地照片，请稍后重试',
        );
      }
      final cleanSource = sourceAlbumTitle?.trim() ?? '';
      final String albumTitle =
          cleanSource.isNotEmpty && cleanSource != '双人默契挑图'
          ? '$cleanSource · 默契精选'
          : '默契精选合册';
      final created = await widget.libraryStore.createAlbumAndFlush(
        title: albumTitle,
        subtitle: '双人默契挑图精选 ${selectedPhotos.length} 帧',
        initialPhotos: selectedPhotos,
      );
      if (mounted) {
        V3HapticsBridge.trigger('heart_bloom');
      }
      return MatchTriageAlbumCreateResult(
        savedCount: created.photos.length,
        albumTitle: created.title,
      );
    } catch (_) {
      return const MatchTriageAlbumCreateResult(
        savedCount: 0,
        errorMessage: '精选相册保存失败，请检查存储空间后重试',
      );
    } finally {
      _triageMutationBusy = false;
    }
  }

  Future<int> _starMatchedPhotosFromTriage(List<String> photoIds) async {
    if (_triageMutationBusy) return -1;
    _triageMutationBusy = true;
    try {
      final bridge = widget.coupleLibraryBridge;
      final coupleStore = _activeCoupleSpaceStore;
      int starred = 0;
      for (final pid in photoIds) {
        final entry = _findPhotoEntryById(pid);
        final targetPhotoId = entry?.photo.id ?? pid;
        if (bridge != null && entry != null) {
          await bridge.toggleFavoriteHeart(
            albumId: entry.album.albumId,
            photoId: targetPhotoId,
            liked: true,
          );
          starred += 1;
        } else {
          if (entry == null &&
              (coupleStore == null || !coupleStore.isPaired)) {
            continue;
          }
          if (entry != null &&
              widget.interactionStore.extraHeartsFor(targetPhotoId) <= 0) {
            widget.interactionStore.addHeart(targetPhotoId);
          }
          if (coupleStore != null && coupleStore.isPaired) {
            await coupleStore.toggleDualHeart(
              photoId: targetPhotoId,
              liked: true,
            );
          }
          starred += 1;
        }
      }
      if (starred > 0) {
        await widget.interactionStore.flush();
        if (mounted) {
          V3HapticsBridge.trigger('heart_bloom');
        }
      }
      return starred;
    } finally {
      _triageMutationBusy = false;
    }
  }

  Future<void> _openCoupleCoManageCenter(
    AdaptivePhotoTheme theme, {
    CoupleCoManageTab initialTab = CoupleCoManageTab.space,
  }) async {
    if (!mounted || _openingCoupleCenter) return;
    _collapseTransientHomeOverlays();
    _openingCoupleCenter = true;
    try {
      final store = _effectiveCoupleSpaceStore;
      final factories = widget.syncTransportFactories;
      final syncBindings = HomeShellPage.buildCoupleSyncConnectionCallbacks(
        store: store,
        factories: factories,
      );
      final albums = widget.libraryStore.albums;
      final AlbumModel? focusedById = _focusedAlbumId == null
          ? null
          : widget.libraryStore.albumById(_focusedAlbumId!);
      final AlbumModel? focused =
          focusedById ?? (albums.isNotEmpty ? albums.first : null);
      final String albumId = focused?.albumId ?? '';
      final String albumTitle = focused?.title ?? '双人默契挑图';
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          builder: (_) => CoupleCoManageCenterPage(
            store: store,
            theme: theme,
            initialTab: initialTab,
            coupleLibraryBridge: widget.coupleLibraryBridge,
            photoThumbnailBuilder: (ctx, photoId) => _buildCouplePhotoImage(
              ctx,
              photoId,
              theme,
              tier: PhotoDecodeTier.microGrid,
              logicalWidth: 84.0,
            ),
            photoPreviewBuilder: (ctx, photoId) => _buildCouplePhotoImage(
              ctx,
              photoId,
              theme,
              tier: PhotoDecodeTier.editorialCard,
            ),
            onOpenPhoto: (photoId) => unawaited(_openPhotoById(photoId, theme)),
            onConnectLan: syncBindings.onConnectLan,
            onConnectLanWithCandidates: syncBindings.onConnectLanWithCandidates,
            albumId: albumId,
            albumTitle: albumTitle,
            // P1-4: 存在 coupleLibraryBridge 时由挑图页实时监听 libraryStore 动态刷新候选池，告别静态快照滞后。
            candidatePhotoIds: widget.coupleLibraryBridge != null
                ? null
                : focused?.photos.map((p) => p.id).toList(growable: false),
            onCreateMatchedAlbum: (photoIds) => _createMatchedAlbumFromTriage(
              photoIds,
              sourceAlbumTitle: albumTitle,
            ),
            onStarMatchedPhotos: _starMatchedPhotosFromTriage,
          ),
        ),
      );
    } finally {
      _openingCoupleCenter = false;
    }
  }

  Future<void> _openCoupleSpaceHub(AdaptivePhotoTheme theme) =>
      _openCoupleCoManageCenter(theme, initialTab: CoupleCoManageTab.space);

  Future<void> _openCoupleSyncCenter(AdaptivePhotoTheme theme) =>
      _openCoupleCoManageCenter(theme, initialTab: CoupleCoManageTab.sync);

  Future<void> _openCoupleActivityFeed(AdaptivePhotoTheme theme) =>
      _openCoupleCoManageCenter(theme, initialTab: CoupleCoManageTab.activity);

  Future<void> _openSettingsSheet(AdaptivePhotoTheme theme) async {
    _collapseTransientHomeOverlays();
    final bool isTabletDevice = AppWindowSpec.of(context).isTabletDevice;
    await showGallerySettingsSheet(
      context,
      libraryStore: widget.libraryStore,
      interactionStore: widget.interactionStore,
      theme: theme,
      vaultStore: VaultScope.readMaybeOf(context),
      ritualsStore: _effectiveRitualsStore,
      coupleSpaceStore: _effectiveCoupleSpaceStore,
      mediaService: MediaImportService.instance,
      onOpenTrashBin: _openTrashBin,
      onOpenVault: () => _openVaultEntry(theme),
      onOpenWidgetStudio: () => _openWidgetStudio(theme),
      onOpenClockAlbum: isTabletDevice
          ? () => unawaited(_openTabletClockAlbum(theme))
          : null,
      onOpenWaxEnvelopeUnseal: () => _openWaxEnvelopeUnseal(theme),
      onOpenCoupleSpaceHub: () => _openCoupleSpaceHub(theme),
      onOpenCoupleSyncCenter: () => _openCoupleSyncCenter(theme),
      onOpenCoupleActivityFeed: () => _openCoupleActivityFeed(theme),
      onRestored: () {
        if (!mounted) return;
        setState(() {
          _isTimelineSelecting = false;
          _selectedCompositeKeys.clear();
          _timelineFilter = TimelineFilter.all;
          _selectedCategory = '全部';
        });
        _categoryPageValue.value = 0.0;
      },
    );
  }

  Future<void> _openWaxEnvelopeUnseal(
    AdaptivePhotoTheme theme, {
    String? initialUri,
  }) async {
    if (!mounted) return;
    _collapseTransientHomeOverlays();
    final rituals = _effectiveRitualsStore;
    if (!rituals.isLoaded) {
      await rituals.load().catchError((Object _) {});
      if (!mounted) return;
    }
    await openWaxEnvelopeUnsealPage(
      context,
      theme: theme,
      libraryStore: widget.libraryStore,
      interactionStore: widget.interactionStore,
      ritualsStore: rituals,
      vaultStore: VaultScope.readMaybeOf(context),
      initialUri: initialUri,
    );
    if (mounted && _activeTab == HomeTab.albums) {
      _scheduleDueCapsuleAutoReveal(delay: const Duration(milliseconds: 300));
    }
  }

  Future<void> _checkPendingEnvelopeUri() async {
    if (!mounted || _handlingEnvelopeUri) return;
    _handlingEnvelopeUri = true;
    try {
      final uri = await WaxEnvelopeService.instance.consumePendingEnvelopeUri();
      if (!mounted || uri == null || uri.trim().isEmpty) return;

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

      await _openWaxEnvelopeUnseal(theme, initialUri: uri.trim());
    } catch (_) {
      // 忽略无效外部信封 URI，保持首页稳定可用
    } finally {
      _handlingEnvelopeUri = false;
    }
  }

  Future<void> _openTimeCapsules(
    AdaptivePhotoTheme theme, {
    int initialTabIndex = 0,
    String? highlightCapsuleId,
  }) async {
    if (!mounted) return;
    _collapseTransientHomeOverlays();
    final rituals = _effectiveRitualsStore;
    if (!rituals.isLoaded) {
      await rituals.load().catchError((Object _) {});
      if (!mounted) return;
    }
    await openTimeCapsulesPage(
      context,
      theme: theme,
      libraryStore: widget.libraryStore,
      ritualsStore: rituals,
      interactionStore: widget.interactionStore,
      coupleSpaceStore: _activeCoupleSpaceStore,
      coupleLibraryBridge: widget.coupleLibraryBridge,
      initialTabIndex: initialTabIndex,
      highlightCapsuleId: highlightCapsuleId,
    );
  }

  Future<void> _openMilestones() async {
    if (!mounted || _milestonesPageOpen) return;
    _collapseTransientHomeOverlays();
    _milestonesPageOpen = true;
    try {
      final rituals = _effectiveRitualsStore;
      if (!rituals.isLoaded) {
        await rituals.load().catchError((Object _) {});
        if (!mounted) return;
      }
      final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: widget.libraryStore.effectiveGalleryTheme(),
        ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
      );
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          builder: (_) => LoveMilestonesPage(
            libraryStore: widget.libraryStore,
            interactionStore: widget.interactionStore,
            ritualsStore: rituals,
            coupleSpaceStore: _activeCoupleSpaceStore,
            onOpenAnniversaries: () => unawaited(
              _openCoupleAnniversaryHub(
                theme,
                initialTab: CoupleHubTab.anniversaries,
                openedFromMilestones: true,
              ),
            ),
          ),
        ),
      );
    } finally {
      _milestonesPageOpen = false;
    }
  }

  Future<void> _handleTapMomentsDayCapsule(
    AdaptivePhotoTheme theme,
    TimeCapsuleEntry capsule,
  ) async {
    if (!mounted || _openingMomentsDayCapsule) return;
    _collapseTransientHomeOverlays();
    final rituals = _effectiveRitualsStore;
    if (capsule.isOpened) {
      _openingMomentsDayCapsule = true;
      try {
        await openTimeCapsuleWithUnifiedReveal(
          context,
          capsule: capsule,
          ritualsStore: rituals,
          theme: theme,
          libraryStore: widget.libraryStore,
          coupleSpaceStore: _activeCoupleSpaceStore,
          coupleLibraryBridge: widget.coupleLibraryBridge,
          isReplay: true,
          skipEnvelopeToLetter: true,
        );
      } finally {
        _openingMomentsDayCapsule = false;
      }
      return;
    }
    if (capsule.isDueAt(DateTime.now())) {
      _openingMomentsDayCapsule = true;
      try {
        await openTimeCapsuleWithUnifiedReveal(
          context,
          capsule: capsule,
          ritualsStore: rituals,
          theme: theme,
          libraryStore: widget.libraryStore,
          coupleSpaceStore: _activeCoupleSpaceStore,
          coupleLibraryBridge: widget.coupleLibraryBridge,
          isReplay: false,
        );
      } finally {
        _openingMomentsDayCapsule = false;
      }
      return;
    }
    await _openTimeCapsules(
      theme,
      initialTabIndex: 0,
      highlightCapsuleId: capsule.id,
    );
  }

  Future<void> _openWidgetStudio(AdaptivePhotoTheme theme) async {
    if (!mounted) return;
    _collapseTransientHomeOverlays();
    final rituals = _effectiveRitualsStore;
    if (!rituals.isLoaded) {
      await rituals.load().catchError((Object _) {});
      if (!mounted) return;
    }
    await showWidgetStudioSheet(
      context,
      theme: theme,
      libraryStore: widget.libraryStore,
      ritualsStore: rituals,
    );
  }

  Future<void> _openMomentsTheaterHub(String? initialDateKey) async {
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => MomentsTheaterHubPage(
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          initialDateKey: initialDateKey,
        ),
      ),
    );
  }

  Future<void> _playDayMemories(
    String dateKey,
    List<LibraryPhotoEntry> entries,
  ) async {
    if (entries.isEmpty) return;
    _collapseTransientHomeOverlays();
    final photos = entries.map((e) => e.photo).toList(growable: false);
    final virtualAlbum = AlbumModel(
      albumId: 'virtual_day_$dateKey',
      title: '$dateKey 的时光',
      date: dateKey,
      subtitle: '当日共 ${photos.length} 帧记忆',
      coupleLabel: widget.libraryStore.coupleLabel,
      coverPhotoId: photos.first.id,
      closingLine: '把这一天的光线与笑声再重温一遍',
      photos: photos,
      category: '拾光月历',
    );
    V3HapticsBridge.trigger('light_tap');
    unawaited(OfflineVisionService.instance.pause());
    try {
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          builder: (_) => MemoryPlayerPage(
            album: virtualAlbum,
            store: widget.interactionStore,
          ),
        ),
      );
    } finally {
      unawaited(OfflineVisionService.instance.resume());
    }
  }

  Future<void> _checkPendingDeepLink() async {
    if (!mounted || _handlingDeepLink) return;
    _handlingDeepLink = true;
    try {
      final link = await _effectiveRitualsStore.consumePendingDeepLink();
      if (!mounted || link == null || link.isEmpty) return;
      await _dispatchDeepLinkMap(link);
    } catch (_) {
      // 忽略无效深链，保持首页稳定可用
    } finally {
      _handlingDeepLink = false;
    }
  }

  Future<void> _dispatchDeepLinkMap(Map<String, dynamic> link) async {
    if (!mounted) return;
    _collapseTransientHomeOverlays();
    String? readStringField(Object? raw) {
      if (raw is! String) return null;
      final trimmed = raw.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    final String? tab = readStringField(link['tab']);
    final String? albumId = readStringField(link['albumId']);
    final String? photoId = readStringField(link['photoId']);
    final bool openPhotoBack = tab == 'photo_back';
    final bool requireVault = link['requireVaultUnlock'] == true;
    if (openPhotoBack) {
      final space = _activeCoupleSpaceStore;
      if (space == null || !space.isPaired || photoId == null || albumId == null) return;
      final engine = space.mergeEngine;
      final record = engine.photos[engine.resolveCanonicalPhotoId(photoId)];
      if (record == null || record.albumId != albumId ||
          !record.isVisibleTo(space.myMemberId) ||
          record.layer != SpaceIsolationLayer.shared ||
          engine.albums[albumId]?.layer != SpaceIsolationLayer.shared) {
        return;
      }
    }

    // 若全局隐私保护锁开启，先经过 VaultGatePage 验证通过后再进入目标页
    final vaultStore = VaultScope.readMaybeOf(context);
    if (vaultStore != null &&
        vaultStore.isInitialized &&
        !vaultStore.isUnlocked &&
        (vaultStore.screenSecureEnabled || requireVault)) {
      final theme = _resolveCurrentTheme(
        _filteredTimelineEntries(widget.libraryStore.allPhotoEntries()),
      );
      await _openVaultEntry(theme, popOnUnlock: true);
      if (!mounted || !vaultStore.isUnlocked) return;
    }

    if (tab == 'moments') {
      if (_activeTab != HomeTab.moments) {
        setState(() {
          _activeTab = HomeTab.moments;
          _isTimelineSelecting = false;
          _selectedCompositeKeys.clear();
        });
      }
      return;
    }
    if (tab == 'timeline') {
      if (_activeTab != HomeTab.timeline) {
        setState(() {
          _activeTab = HomeTab.timeline;
        });
      }
      return;
    }

    if (albumId != null && albumId.isNotEmpty) {
      final album = widget.libraryStore.albumById(albumId);
      if (album != null) {
        if (photoId != null && photoId.isNotEmpty) {
          final hiddenIds = openPhotoBack ? _collectHiddenPhotoIdsForSmartSuggestions() : const <String>{};
          final photos = album.photos.where((photo) => !hiddenIds.contains(photo.id)).toList(growable: false);
          final idx = photos.indexWhere((p) => p.id == photoId);
          if (idx >= 0) {
            final entries = photos
                .map((p) => LibraryPhotoEntry(album: album, photo: p))
                .toList(growable: false);
            await _openPhotoEntriesViewer(
              entries,
              idx,
              resolveRect: null,
              initialPhotoBack: openPhotoBack,
            );
            return;
          }
        }
        await _openAlbum(album);
        return;
      }
    }

    if (!openPhotoBack && photoId != null && photoId.isNotEmpty) {
      final all = widget.libraryStore.allPhotoEntries();
      final idx = all.indexWhere((e) => e.photo.id == photoId);
      if (idx >= 0) {
        await _openPhotoEntriesViewer(all, idx, resolveRect: null);
      }
    }
  }

  Future<void> _playCapsuleMemory(MemoriesCapsulePayload capsule) async {
    if (capsule.entries.isEmpty) return;
    _collapseTransientHomeOverlays();
    final photos = capsule.entries.map((e) => e.photo).toList(growable: false);
    final firstPhoto = photos.first;
    final closingLine = switch (capsule.kind) {
      MemoriesCapsuleKind.combined => '年年今日，相伴如初，每一帧都值得再看一遍',
      MemoriesCapsuleKind.onThisDay => '往年今日的风与光线，此刻依然温柔如初',
      MemoriesCapsuleKind.milestone => '走过的每一天，都写进了只属于你们的星河里',
    };
    final virtualAlbum = AlbumModel(
      albumId: 'virtual_capsule_${capsule.dateKey}',
      title: capsule.title,
      date: capsule.dateKey,
      subtitle: capsule.subtitle,
      coupleLabel: widget.libraryStore.coupleLabel,
      coverPhotoId: firstPhoto.id,
      closingLine: closingLine,
      photos: photos,
      category: capsule.badgeLabel,
    );
    V3HapticsBridge.trigger('light_tap');
    unawaited(OfflineVisionService.instance.pause());
    try {
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          builder: (_) => MemoryPlayerPage(
            album: virtualAlbum,
            store: widget.interactionStore,
          ),
        ),
      );
    } finally {
      unawaited(OfflineVisionService.instance.resume());
    }
  }

  Future<void> _handleCreateAlbum(AdaptivePhotoTheme theme) async {
    if (_createAlbumBusy) return;
    _collapseTransientHomeOverlays();
    _createAlbumBusy = true;
    try {
      final String? preselectedCategory =
          _selectedCategory != '全部' &&
                  widget.libraryStore.categories.contains(_selectedCategory)
              ? _selectedCategory
              : null;
      final created = await showCreateOrEditAlbumSheet(
        context,
        libraryStore: widget.libraryStore,
        theme: theme,
        initialCategory: preselectedCategory,
      );
      if (created != null && mounted) {
        if (_activeTab != HomeTab.albums) {
          setState(() {
            _activeTab = HomeTab.albums;
          });
        }
        final String targetTab =
            created.category.trim().isEmpty ? '全部' : created.category;
        if (_selectedCategory != '全部' && _selectedCategory != targetTab) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _selectCategoryTab(targetTab);
            }
          });
        }
      }
    } finally {
      _createAlbumBusy = false;
    }
  }

  String? _resolvePreferredImportAlbumId() {
    final store = widget.libraryStore;
    final focused = _focusedAlbumId;
    if (focused != null && store.albumById(focused) != null) {
      return focused;
    }
    final categoryAlbums = store.albumsForCategory(_selectedCategory);
    if (categoryAlbums.isNotEmpty) {
      return categoryAlbums.first.albumId;
    }
    if (store.albums.isNotEmpty) {
      return store.albums.first.albumId;
    }
    return null;
  }

  Future<void> _handleQuickImportFromTimeline(AdaptivePhotoTheme theme) async {
    if (_importFlowBusy) return;
    _collapseTransientHomeOverlays();
    _importFlowBusy = true;
    try {
      await _runLocalPickerImportFlow(theme);
    } finally {
      _importFlowBusy = false;
    }
  }

  /// V8.0 极速 1 步直达内置全分类选图器：预选当前聚焦相册，选完一步归类落库，0 二次套娃弹窗。
  Future<void> _runLocalPickerImportFlow(
    AdaptivePhotoTheme theme, {
    String? initialAlbumId,
    bool lockTargetAlbum = false,
  }) async {
    final result = await showLocalMediaPickerPage(
      context,
      theme: theme,
      libraryStore: widget.libraryStore,
      initialAlbumId: initialAlbumId ?? _resolvePreferredImportAlbumId(),
      lockTargetAlbum: lockTargetAlbum,
      enableBackgroundImport: true,
    );
    if (result == null || result.queuedInBackground || result.records.isEmpty || !mounted) {
      return;
    }
    final store = widget.libraryStore;
    final String? safeTargetId = store.albumById(result.targetAlbumId) != null
        ? result.targetAlbumId
        : store.albums.firstOrNull?.albumId;
    if (safeTargetId == null) {
      GlassToast.show(
        context,
        '目标相册已移除，请先新建相册后再导入',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    try {
      await store.addPhotosToAlbum(safeTargetId, result.records);
      if (mounted &&
          await saveImportedPhotos(
            context,
            store,
            result.records,
            theme: theme,
          )) {
        V3HapticsBridge.trigger('heart_bloom');
      }
    } catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        _describeTrashFailure(error, fallback: '收录照片失败，请稍后重试'),
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    }
  }

  /// V8.0-M3 「扫描今日拍摄 & AI 智能分类选图」极速入库流：
  /// 选完一步归类落库，同时将预计算的端侧 AI 标签写入新照片并同步 SQLite 检索索引（零重复推理）。
  Future<void> _runTodayCaptureScanFlow(AdaptivePhotoTheme theme) async {
    if (_todayCaptureScanBusy) return;
    _todayCaptureScanBusy = true;
    try {
      await _runTodayCaptureScanFlowLocked(theme);
    } finally {
      _todayCaptureScanBusy = false;
    }
  }

  Future<void> _runTodayCaptureScanFlowLocked(AdaptivePhotoTheme theme) async {
    final result = await openTodayCaptureScanPage(
      context,
      theme: theme,
      libraryStore: widget.libraryStore,
      initialAlbumId: _resolvePreferredImportAlbumId(),
    );
    if (result == null || result.records.isEmpty || !mounted) return;
    final store = widget.libraryStore;
    final String? safeTargetId = store.albumById(result.targetAlbumId) != null
        ? result.targetAlbumId
        : store.albums.firstOrNull?.albumId;
    if (safeTargetId == null) {
      GlassToast.show(
        context,
        '目标相册已移除，请先新建相册后再导入',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    try {
      final addedPhotos = await store.addPhotosToAlbum(
        safeTargetId,
        result.records,
      );
      if (addedPhotos.isNotEmpty && result.visionByRecordIndex.isNotEmpty) {
        final visionMap =
            <
              String,
              ({List<String> autoTags, int faceCount, int? modelVersion})
            >{};
        final count = addedPhotos.length < result.records.length
            ? addedPhotos.length
            : result.records.length;
        for (var i = 0; i < count; i++) {
          final meta = result.visionByRecordIndex[i];
          if (meta == null) continue;
          visionMap[addedPhotos[i].id] = (
            autoTags: meta.autoTags,
            faceCount: meta.faceCount,
            modelVersion: OfflineVisionService.currentModelVersion,
          );
        }
        if (visionMap.isNotEmpty) {
          store.applyPhotoVisionResults(visionMap);
        }
      }
      if (mounted &&
          await saveImportedPhotos(
            context,
            store,
            result.records,
            theme: theme,
          )) {
        V3HapticsBridge.trigger('heart_bloom');
        unawaited(
          OfflineVisionService.instance
              .syncSearchIndex(
                store,
                widget.interactionStore,
                coupleSpaceStore: _activeCoupleSpaceStore,
              )
              .catchError((Object _) => (ok: false, indexedCount: 0, engine: 'plain')),
        );
      }
    } catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        _describeTrashFailure(error, fallback: '导入今日拍摄照片失败，请稍后重试'),
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    }
  }

  /// 拍一张立刻收录：一级直连系统相机快拍并收入目标相册。
  Future<void> _runQuickCaptureFlow(AdaptivePhotoTheme theme) async {
    if (_quickCaptureBusy) return;
    _quickCaptureBusy = true;
    try {
      await _runQuickCaptureFlowLocked(theme);
    } finally {
      _quickCaptureBusy = false;
    }
  }

  Future<void> _runQuickCaptureFlowLocked(AdaptivePhotoTheme theme) async {
    final service = MediaImportService.instance;
    final result = await service.capturePhotoDetailed();
    if (!mounted) return;
    final message = formatImportStatusMessage(result);
    if (message != null) {
      GlassToast.show(
        context,
        message,
        theme: theme,
        icon: result.status == MediaImportStatus.failure
            ? Icons.error_outline_rounded
            : Icons.info_outline_rounded,
        duration: const Duration(milliseconds: 2400),
      );
    }
    if (result.photos.isEmpty) return;

    final store = widget.libraryStore;
    String? targetAlbumId = _resolvePreferredImportAlbumId();
    if (targetAlbumId == null) {
      final created = await showCreateOrEditAlbumSheet(
        context,
        libraryStore: store,
        theme: theme,
      );
      targetAlbumId = created?.albumId;
    }
    if (targetAlbumId == null ||
        store.albumById(targetAlbumId) == null ||
        !mounted) {
      return;
    }
    try {
      await store.addPhotosToAlbum(targetAlbumId, result.photos);
      if (mounted &&
          await saveImportedPhotos(
            context,
            store,
            result.photos,
            theme: theme,
          )) {
        V3HapticsBridge.trigger('heart_bloom');
      }
    } catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        _describeTrashFailure(error, fallback: '保存拍摄照片失败，请稍后重试'),
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    }
  }

  void _dismissPlusMenu() {
    if (_plusMenuExpanded.value) {
      _plusMenuExpanded.value = false;
    }
  }

  Future<void> _handlePhonePlusActionSelected(
    String action,
    AdaptivePhotoTheme theme,
  ) async {
    _dismissPlusMenu();
    if (_importFlowBusy) return;
    _importFlowBusy = true;
    try {
      await _executePlusCreationAction(action, theme);
    } finally {
      _importFlowBusy = false;
    }
  }

  Future<void> _executePlusCreationAction(
    String action,
    AdaptivePhotoTheme theme,
  ) async {
    if (!mounted) return;
    if (action == 'import_photos') {
      await _runLocalPickerImportFlow(theme);
    } else if (action == 'scan_today_captures') {
      await _runTodayCaptureScanFlow(theme);
    } else if (action == 'time_frame_camera') {
      await openTimeFrameCameraPage(
        context,
        theme: theme,
        libraryStore: widget.libraryStore,
        initialTargetAlbumId: _resolvePreferredImportAlbumId(),
      );
    } else if (action == 'editorial_collage') {
      await openEditorialCollageStudioPage(
        context,
        theme: theme,
        libraryStore: widget.libraryStore,
      );
    } else if (action == 'unseal_envelope') {
      await _openWaxEnvelopeUnseal(theme);
    } else if (action == 'capture_photo') {
      await _runQuickCaptureFlow(theme);
    } else if (action == 'new_album') {
      await _handleCreateAlbum(theme);
    } else if (action == 'new_category') {
      final name = await showCategoryNameDialog(context, theme: theme);
      if (!mounted) return;
      if (name != null && widget.libraryStore.addCategory(name)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _selectCategoryTab(name);
        });
      }
    } else if (action == 'couple_quick_pair') {
      await _openCoupleSpaceHub(theme);
    } else if (action == 'couple_match_triage') {
      await _openCoupleCoManageCenter(
        theme,
        initialTab: CoupleCoManageTab.triage,
      );
    } else if (action == 'couple_activity_feed') {
      await _openCoupleActivityFeed(theme);
    }
  }

  Future<void> _handleDockPlusPressed(AdaptivePhotoTheme theme) async {
    if (_importFlowBusy) return;
    // V11.5：跨 Tab（相册 / 照片 / 拾光）点击 `+` 行为 100% 一致，收敛为 4 项高频创作：
    // 导入照片 / 拍一张 / 新建相册 / 拼图同框。
    // 严格设备隔离：仅纯手机端（!isTabletDevice）启用底部液态玻璃 Dock 原地展开快捷菜单；
    // 平板横屏左轨与平板竖屏保持原有 showGalleryModalSheet 创作弹层零回归。
    if (!AppWindowSpec.of(context).isTabletDevice) {
      V3HapticsBridge.trigger('light_tap');
      final bool willExpand = !_plusMenuExpanded.value;
      if (willExpand) {
        FocusManager.instance.primaryFocus?.unfocus();
        _presencePillController.collapse();
        _dockDimmed.value = false;
        _dockRestoreTimer?.cancel();
      }
      _plusMenuExpanded.value = willExpand;
      return;
    }
    _collapseTransientHomeOverlays();
    _importFlowBusy = true;
    try {
      V3HapticsBridge.trigger('light_tap');
      final action = await showGalleryModalSheet<String>(
        context: context,
        theme: theme,
        sheetKey: const Key('home_plus_creation_sheet'),
        contentPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        maxHeightFactor: 0.72,
        builder: (sheetCtx) {
          var popped = false;
          void popChoice(String value) {
            if (popped || ModalRoute.of(sheetCtx)?.isCurrent != true) return;
            popped = true;
            Navigator.of(sheetCtx).pop(value);
          }

          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                ListTile(
                  key: const Key('plus_action_import_photos'),
                  leading: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: theme.controlActiveBg,
                    ),
                    child: Icon(
                      Icons.photo_library_outlined,
                      size: 19,
                      color: theme.controlActiveFg,
                    ),
                  ),
                  title: Text(
                    '导入照片',
                    style: AppTheme.bodyStyle.copyWith(
                      color: theme.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    '从设备相册批量挑选，一步归类收录',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.secondaryMetaStyle.copyWith(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: theme.accent,
                  ),
                  onTap: () => popChoice('import_photos'),
                ),
                Divider(height: 1, color: theme.dividerColor),
                ListTile(
                  key: const Key('plus_action_capture_photo'),
                  leading: Icon(
                    Icons.photo_camera_outlined,
                    color: theme.accent,
                  ),
                  title: Text(
                    '拍一张',
                    style: AppTheme.bodyStyle.copyWith(
                      color: theme.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    '快拍新瞬间并自动收入当前相册',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.secondaryMetaStyle.copyWith(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: theme.textSecondary,
                  ),
                  onTap: () => popChoice('capture_photo'),
                ),
                Divider(height: 1, color: theme.dividerColor),
                ListTile(
                  key: const Key('plus_action_new_album'),
                  leading: Icon(
                    Icons.create_new_folder_outlined,
                    color: theme.accent,
                  ),
                  title: Text(
                    '新建相册',
                    style: AppTheme.bodyStyle.copyWith(
                      color: theme.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    '可命名、选分类并立刻导入照片',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.secondaryMetaStyle.copyWith(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: theme.textSecondary,
                  ),
                  onTap: () => popChoice('new_album'),
                ),
                Divider(height: 1, color: theme.dividerColor),
                ListTile(
                  key: const Key('plus_action_editorial_collage'),
                  leading: Icon(
                    Icons.auto_awesome_mosaic_outlined,
                    color: theme.accent,
                  ),
                  title: Text(
                    '拼图同框',
                    style: AppTheme.bodyStyle.copyWith(
                      color: theme.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    '极简杂志、35mm胶片、拍立得与旧照柔光同框',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.secondaryMetaStyle.copyWith(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: theme.textSecondary,
                  ),
                  onTap: () => popChoice('editorial_collage'),
                ),
              ],
            ),
          );
        },
      );

      if (!mounted || action == null) return;
      await _executePlusCreationAction(action, theme);
    } finally {
      _importFlowBusy = false;
    }
  }

  Future<void> _showCategoryContextMenu(
    String category,
    AdaptivePhotoTheme theme,
  ) async {
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    final action = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      title: '管理分类 · $category',
      contentPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      maxHeightFactor: 0.72,
      builder: (sheetCtx) {
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(Icons.edit_outlined, color: theme.accent),
                title: Text(
                  '重命名分类',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('rename'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: theme.dangerColor,
                ),
                title: Text(
                  '删除此分类',
                  style: ThemeTypography.bodyStyle(color: theme.dangerColor),
                ),
                subtitle: Text(
                  '该分类下的相册不会删除，将保留在「全部」中',
                  style: ThemeTypography.metaStyle(
                    fontSize: 11.5,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('delete'),
              ),
            ],
          ),
        );
      },
    );

    if (!mounted) return;
    if (action == 'rename') {
      final renamed = await showCategoryNameDialog(
        context,
        theme: theme,
        title: '重命名分类',
        initialValue: category,
        existingNames: widget.libraryStore.categories,
      );
      if (renamed != null) {
        final trimmed = renamed.trim();
        final prevSelected = _selectedCategory;
        if (widget.libraryStore.renameCategory(category, trimmed)) {
          if ((prevSelected == category || _selectedCategory == trimmed) &&
              mounted) {
            setState(() => _selectedCategory = trimmed);
          }
        } else if (mounted) {
          GlassToast.show(
            context,
            '分类名称无效或已存在',
            theme: theme,
            icon: Icons.info_outline_rounded,
          );
        }
      }
    } else if (action == 'delete') {
      if (_selectedCategory == category) {
        _selectedCategory = '全部';
        _categoryPageValue.value = 0.0;
      }
      widget.libraryStore.deleteCategory(category);
    }
  }

  Future<void> _showAlbumContextMenu(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    final action = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      title: album.title,
      contentPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      maxHeightFactor: 0.78,
      builder: (sheetCtx) {
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(
                  album.isPinned
                      ? Icons.push_pin_rounded
                      : Icons.push_pin_outlined,
                  color: theme.accent,
                ),
                title: Text(
                  album.isPinned ? '取消置顶' : '置顶到大画报位置',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('pin'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(Icons.edit_outlined, color: theme.accent),
                title: Text(
                  '编辑相册与分类',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('edit'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(
                  Icons.add_photo_alternate_outlined,
                  color: theme.accent,
                ),
                title: Text(
                  '添置新照片到本册',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('add_photos'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('home_album_quick_triage_tile'),
                leading: Icon(Icons.bolt_rounded, color: theme.accent),
                title: Text(
                  '闪电筛图',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                subtitle: Text(
                  '左滑待删 · 右滑保留 · 上滑心动',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('triage'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: theme.dangerColor,
                ),
                title: Text(
                  '删除此相册',
                  style: ThemeTypography.bodyStyle(color: theme.dangerColor),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('delete'),
              ),
            ],
          ),
        );
      },
    );

    if (!mounted) return;
    if (action == 'pin') {
      widget.libraryStore.updateAlbum(
        albumId: album.albumId,
        isPinned: !album.isPinned,
      );
    } else if (action == 'edit') {
      await showCreateOrEditAlbumSheet(
        context,
        libraryStore: widget.libraryStore,
        theme: theme,
        existingAlbum: album,
      );
    } else if (action == 'add_photos') {
      if (_importFlowBusy) return;
      _importFlowBusy = true;
      try {
        await _runLocalPickerImportFlow(
          theme,
          initialAlbumId: album.albumId,
          lockTargetAlbum: true,
        );
      } finally {
        _importFlowBusy = false;
      }
    } else if (action == 'triage') {
      await _openQuickTriageForAlbum(album, theme);
    } else if (action == 'delete') {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (dCtx) => AlertDialog(
          backgroundColor: theme.paperFrameBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          title: Text('删除「${album.title}」？',
              style: TextStyle(color: theme.textPrimary, fontSize: 17)),
          content: Text(
            '该相册及其内的 ${album.photos.length} 张照片将移入「最近删除」，30 天内可随时恢复。',
            style: TextStyle(color: theme.textSecondary, fontSize: 13.5),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                Navigator.of(dCtx).pop(false);
              },
              child: Text('再想想', style: TextStyle(color: theme.textSecondary)),
            ),
            TextButton(
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                Navigator.of(dCtx).pop(true);
              },
              child: Text('移入回收站',
                  style: TextStyle(color: theme.dangerColor)),
            ),
          ],
        ),
      );
      if (confirm == true && mounted && !_trashMutationBusy) {
        _trashMutationBusy = true;
        try {
          final batchId = await widget.libraryStore.softDeleteAlbum(
            album.albumId,
          );
          if (batchId != null && mounted) {
            V3HapticsBridge.trigger('light_tap');
            _showSoftDeleteUndoSnackBar(
              message: '已将「${album.title}」移入最近删除（保留 30 天）',
              batchId: batchId,
              theme: theme,
              undoSuccessMessage: '已撤销删除，恢复相册「${album.title}」',
            );
          }
        } catch (error) {
          if (mounted) {
            final reason = _describeTrashFailure(
              error,
              fallback: '移入最近删除失败，原相册已保留，请重试',
            );
            GlassToast.show(
              context,
              reason,
              theme: theme,
              icon: Icons.error_outline_rounded,
            );
          }
        } finally {
          _trashMutationBusy = false;
        }
      }
    }
  }

  Future<void> _openPhotoEntriesViewer(
    List<LibraryPhotoEntry> entries,
    int index, {
    required Rect? Function(String photoId)? resolveRect,
    ImageProvider? initialProvider,
    bool initialCoViewing = false,
    bool initialPhotoBack = false,
  }) async {
    if (entries.isEmpty || index < 0 || index >= entries.length) return;
    _collapseTransientHomeOverlays();
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final int currentGridColumns = _gridColumnsNotifier.value;
    final tier = currentGridColumns <= 2
        ? PhotoDecodeTier.editorialCard
        : PhotoDecodeTier.microGrid;

    final initial = entries[index].photo;
    final double cellLogicalWidth =
        screenWidth / (currentGridColumns > 0 ? currentGridColumns : 1);
    final ImageProvider resolvedInitialProvider =
        initialProvider ??
        PhotoImageProviders.stillForTier(
          initial.assetPath,
          tier: tier,
          logicalScreenWidth: cellLogicalWidth,
          devicePixelRatio: dpr,
          isAnimated: initial.isAnimatedImage,
          sha256: initial.sha256,
        );
    final thumbProviders = _LazyPhotoThumbProviderMap(
      entries: entries,
      seedPhotoId: initial.id,
      seedProvider: resolvedInitialProvider,
      resolveFallback: (photo) => PhotoImageProviders.stillForTier(
        photo.assetPath,
        tier: tier,
        logicalScreenWidth: cellLogicalWidth,
        devicePixelRatio: dpr,
        isAnimated: photo.isAnimatedImage,
        sha256: photo.sha256,
      ),
    );

    final handle = PhotoZoomHandle(
      initialPhoto: initial,
      initialProvider: resolvedInitialProvider,
      sourceRadius: 10.0,
    );

    final AppWindowSpec windowSpec = AppWindowSpec.of(context);
    final double spreadRightWidth = screenWidth >= 1024.0
        ? 372.0
        : (screenWidth * 0.40).clamp(320.0, 368.0);
    final EdgeInsets targetStageInsets = windowSpec.useLeftNavRail
        ? EdgeInsets.only(right: spreadRightWidth)
        : EdgeInsets.zero;

    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      PhotoZoomRoute(
        handle: handle,
        resolveSourceRect: resolveRect ?? (_) => null,
        hiddenPhotoIdNotifier: _hiddenSourcePhotoId,
        targetStageInsets: targetStageInsets,
        pageBuilder: (routeCtx, routeAnimation, hideViewerPhotoNotifier) {
          return PhotoViewerPage(
            entries: entries,
            initialIndex: index,
            interactionStore: widget.interactionStore,
            libraryStore: widget.libraryStore,
            thumbnailProviders: thumbProviders,
            ritualsStore: _effectiveRitualsStore,
            coupleSpaceStore: _activeCoupleSpaceStore,
            initialCoViewing: initialCoViewing,
            initialPhotoBack: initialPhotoBack,
            zoomHandle: handle,
            hideViewerPhotoNotifier: hideViewerPhotoNotifier,
            hiddenSourcePhotoIdNotifier: _hiddenSourcePhotoId,
            onRequestEditPhoto: (ctx, entry) {
              return showEditPhotoMetaDialog(
                ctx,
                libraryStore: widget.libraryStore,
                entry: entry,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: _effectiveThemeId(widget.libraryStore),
                  photo: entry.photo,
                  ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
                ),
              );
            },
            onRequestMovePhoto: (ctx, entry) async {
              final targetId = await showMovePhotosSheet(
                ctx,
                libraryStore: widget.libraryStore,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: _effectiveThemeId(widget.libraryStore),
                  photo: entry.photo,
                  ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
                ),
                excludeAlbumId: entry.album.albumId,
              );
              if (targetId != null) {
                widget.libraryStore.movePhotos(
                  fromAlbumId: entry.album.albumId,
                  toAlbumId: targetId,
                  photoIds: <String>[entry.photo.id],
                );
              }
            },
          );
        },
      ),
    );
  }

  Future<void> _moveSelectedTimelinePhotos(
    List<LibraryPhotoEntry> allEntries,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedCompositeKeys.isEmpty) return;
    final targetAlbumId = await showMovePhotosSheet(
      context,
      libraryStore: widget.libraryStore,
      theme: theme,
    );
    if (targetAlbumId == null || !mounted) return;

    final groupedByFrom = <String, List<String>>{};
    for (final entry in allEntries) {
      if (_selectedCompositeKeys.contains(_compositeKey(entry)) &&
          entry.album.albumId != targetAlbumId) {
        groupedByFrom
            .putIfAbsent(entry.album.albumId, () => <String>[])
            .add(entry.photo.id);
      }
    }
    for (final kv in groupedByFrom.entries) {
      widget.libraryStore.movePhotos(
        fromAlbumId: kv.key,
        toAlbumId: targetAlbumId,
        photoIds: kv.value,
      );
    }
    setState(() {
      _selectedCompositeKeys.clear();
      _isTimelineSelecting = false;
    });
    V3HapticsBridge.trigger('heart_bloom');
  }

  Future<void> _batchEditSelectedTimelinePhotos(
    List<LibraryPhotoEntry> allEntries,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedCompositeKeys.isEmpty) return;
    final selectedEntries = allEntries
        .where((e) => _selectedCompositeKeys.contains(_compositeKey(e)))
        .toList(growable: false);
    if (selectedEntries.isEmpty) return;

    final result = await showBatchEditPhotosMetaDialog(
      context,
      theme: theme,
      selectedCount: selectedEntries.length,
      initialDateLabel: selectedEntries.first.photo.dateLabel,
    );
    if (result == null || !mounted) return;
    if (result.location == null && result.dateLabel == null) {
      GlassToast.show(
        context,
        '未填写地点或日期，已保留当前选区',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }

    final groupedByAlbum = <String, List<String>>{};
    for (final entry in selectedEntries) {
      groupedByAlbum
          .putIfAbsent(entry.album.albumId, () => <String>[])
          .add(entry.photo.id);
    }
    final updated = widget.libraryStore.batchUpdatePhotosMeta(
      albumPhotoIds: groupedByAlbum,
      location: result.location,
      dateLabel: result.dateLabel,
    );
    if (updated <= 0) {
      GlassToast.show(
        context,
        '未修改任何字段，已保留当前选区',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    setState(() {
      _selectedCompositeKeys.clear();
      _isTimelineSelecting = false;
    });
    V3HapticsBridge.trigger('glass_switch');
    GlassToast.show(
      context,
      '已更新 $updated 张照片信息',
      theme: theme,
      icon: Icons.check_circle_outline_rounded,
    );
  }

  Future<void> _collageSelectedTimelinePhotos(
    List<LibraryPhotoEntry> allEntries,
    AdaptivePhotoTheme theme,
  ) async {
    final selectedEntries = allEntries
        .where((e) => _selectedCompositeKeys.contains(_compositeKey(e)))
        .toList(growable: false);
    if (selectedEntries.length < 2 || selectedEntries.length > 6) return;
    V3HapticsBridge.trigger('light_tap');
    await openEditorialCollageStudioPage(
      context,
      theme: theme,
      libraryStore: widget.libraryStore,
      initialEntries: selectedEntries,
    );
  }

  Future<void> _compareSelectedTimelinePhotos(
    List<LibraryPhotoEntry> allEntries,
    AdaptivePhotoTheme theme,
  ) async {
    final selectedEntries = allEntries
        .where((e) => _selectedCompositeKeys.contains(_compositeKey(e)))
        .toList(growable: false);
    if (selectedEntries.length != 2) return;
    final entryA = selectedEntries[0];
    final entryB = selectedEntries[1];
    final sharedAlbumId = entryA.album.albumId == entryB.album.albumId
        ? entryA.album.albumId
        : null;

    String? eliminatedBatchId;
    String? eliminatedCompositeKey;

    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => PhotoComparePage(
          photoA: entryA.photo,
          photoB: entryB.photo,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          albumId: sharedAlbumId,
          onEliminate: (target) async {
            final ownerAlbumId = target.id == entryA.photo.id
                ? entryA.album.albumId
                : entryB.album.albumId;
            final batchId = await widget.libraryStore.softDeletePhotos(
              albumId: ownerAlbumId,
              photoIds: <String>[target.id],
            );
            if (batchId == null) {
              throw const AlbumDeletionException(
                committed: false,
                cause: 'soft_delete_failed',
              );
            }
            eliminatedBatchId = batchId;
            eliminatedCompositeKey = '$ownerAlbumId::${target.id}';
          },
        ),
      ),
    );

    if (!mounted || eliminatedBatchId == null) return;
    setState(() {
      if (eliminatedCompositeKey != null) {
        _selectedCompositeKeys.remove(eliminatedCompositeKey);
      }
    });
    _showSoftDeleteUndoSnackBar(
      message: '已将淘汰照片移入最近删除（保留 30 天）',
      batchId: eliminatedBatchId!,
      theme: theme,
    );
  }

  Future<void> _moveSelectedTimelinePhotosToVault(
    List<LibraryPhotoEntry> allEntries,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedCompositeKeys.isEmpty || _isVaultBusy) return;
    final vaultStore = VaultScope.readMaybeOf(context);
    if (vaultStore == null) {
      GlassToast.show(
        context,
        '当前环境暂未启用隐私暗室',
        theme: theme,
        icon: Icons.lock_outline_rounded,
      );
      return;
    }
    _isVaultBusy = true;
    try {
      if (!vaultStore.isInitialized || !vaultStore.isUnlocked) {
        await _openVaultEntry(theme, popOnUnlock: true);
        if (!mounted || !vaultStore.isUnlocked) return;
      }

      final groupedByFrom = <String, List<String>>{};
      var localCount = 0;
      for (final entry in allEntries) {
        if (_selectedCompositeKeys.contains(_compositeKey(entry))) {
          if (entry.photo.isLocalFile) {
            localCount++;
            groupedByFrom
                .putIfAbsent(entry.album.albumId, () => <String>[])
                .add(entry.photo.id);
          }
        }
      }
      if (localCount == 0) {
        GlassToast.show(
          context,
          '内置示例照片不支持移入暗室，请选择已导入的照片',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }

      var completedTotal = 0;
      var hasInProgress = false;
      final processedKeys = <String>{};
      String? failedMessage;

      try {
        for (final kv in groupedByFrom.entries) {
          final result = await vaultStore.movePhotosToVaultDetailed(
            libraryStore: widget.libraryStore,
            interactionStore: widget.interactionStore,
            sourceAlbumId: kv.key,
            photoIds: kv.value,
          );
          if (result.isCompleted) {
            completedTotal += result.count;
            for (final pid in kv.value) {
              processedKeys.add('${kv.key}::$pid');
            }
          } else if (result.isInProgress) {
            hasInProgress = true;
            for (final pid in kv.value) {
              processedKeys.add('${kv.key}::$pid');
            }
          } else if (result.isFailed) {
            final msg = result.message.trim();
            failedMessage = msg.isNotEmpty
                ? msg
                : DiagnosticLogService.describeStructuredError(result.errorCode);
            break;
          }
        }
      } on VaultException catch (error) {
        failedMessage = error.code == 'busy'
            ? '暗室操作正在进行，请稍候'
            : DiagnosticLogService.describeStructuredError(error.code);
      } catch (_) {
        failedMessage = '移入隐私暗室失败，请稍后重试';
      }

      if (!mounted) return;
      if (processedKeys.isNotEmpty) {
        setState(() {
          _selectedCompositeKeys.removeAll(processedKeys);
          if (failedMessage == null || _selectedCompositeKeys.isEmpty) {
            _selectedCompositeKeys.clear();
            _isTimelineSelecting = false;
          }
        });
      }

      if (hasInProgress) {
        V3HapticsBridge.trigger('light_tap');
        GlassToast.show(
          context,
          failedMessage != null
              ? '部分迁移尚在处理，原文件清理或后续收尾将自动继续（$failedMessage）'
              : '迁移尚在处理，原文件清理或后续收尾将自动继续',
          theme: theme,
          icon: Icons.schedule_rounded,
        );
        return;
      }

      if (failedMessage != null) {
        GlassToast.show(
          context,
          completedTotal > 0
              ? '已移入 $completedTotal 张，其余移入失败：$failedMessage'
              : failedMessage,
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
        return;
      }

      if (completedTotal > 0) {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          '已移入隐私暗室（共 $completedTotal 张）',
          theme: theme,
          icon: Icons.lock_rounded,
        );
      }
    } finally {
      _isVaultBusy = false;
    }
  }

  Future<void> _deleteSelectedTimelinePhotos(
    List<LibraryPhotoEntry> allEntries,
    AdaptivePhotoTheme theme,
  ) async {
    if (_trashMutationBusy || _selectedCompositeKeys.isEmpty) return;

    final groupedByFrom = <String, List<String>>{};
    var totalSelected = 0;
    for (final entry in allEntries) {
      if (_selectedCompositeKeys.contains(_compositeKey(entry))) {
        groupedByFrom
            .putIfAbsent(entry.album.albumId, () => <String>[])
            .add(entry.photo.id);
        totalSelected++;
      }
    }
    if (groupedByFrom.isEmpty) return;

    _trashMutationBusy = true;
    try {
      final batchId = await widget.libraryStore.softDeletePhotoBatch(
        groupedByFrom,
      );
      if (!mounted) return;
      if (batchId != null) {
        setState(() {
          _selectedCompositeKeys.clear();
          _isTimelineSelecting = false;
        });
        V3HapticsBridge.trigger('light_tap');
        _showSoftDeleteUndoSnackBar(
          message: '已将 $totalSelected 张照片移入最近删除（保留 30 天）',
          batchId: batchId,
          theme: theme,
        );
      }
    } catch (error) {
      if (mounted) {
        final reason = _describeTrashFailure(
          error,
          fallback: '移入最近删除失败，所选照片已保留，请重试',
        );
        GlassToast.show(
          context,
          reason,
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      _trashMutationBusy = false;
    }
  }

  void _handleSelectHomeTab(HomeTab tab) {
    if (_activeTab == tab) {
      _collapseTransientHomeOverlays();
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    _dockDimmed.value = false;
    _collapseTransientHomeOverlays();
    setState(() {
      _activeTab = tab;
      if (tab != HomeTab.timeline) {
        _isTimelineSelecting = false;
        _selectedCompositeKeys.clear();
      }
    });
    if (tab == HomeTab.albums) {
      _scheduleDueCapsuleAutoReveal(
        delay: const Duration(milliseconds: 300),
      );
    }
  }

  Future<void> _handlePresenceCoViewTap(AdaptivePhotoTheme theme) async {
    if (!mounted || _openingCoViewFromPresence || _openingPhotoViewer) return;
    _openingCoViewFromPresence = true;
    try {
      _collapseTransientHomeOverlays();
      final coupleStore = _activeCoupleSpaceStore;
      final coView = coupleStore?.coViewState;
      if (coView != null &&
          coView.isFollowing &&
          coView.activePhotoId.isNotEmpty &&
          coView.leaderDeviceId != coupleStore?.myDeviceId) {
        await _joinPartnerCoView(coView, theme);
        return;
      }
      final preferredAlbumId = _resolvePreferredImportAlbumId();
      final preferredAlbum = preferredAlbumId == null
          ? null
          : widget.libraryStore.albumById(preferredAlbumId);
      if (preferredAlbum != null && preferredAlbum.photos.isNotEmpty) {
        await _openPhotoById(
          preferredAlbum.photos.first.id,
          theme,
          initialCoViewing: true,
          preferredAlbumId: preferredAlbum.albumId,
        );
        return;
      }
      final all = widget.libraryStore.allPhotoEntries();
      if (all.isNotEmpty) {
        _openingPhotoViewer = true;
        try {
          await _openPhotoEntriesViewer(
            all,
            0,
            resolveRect: null,
            initialCoViewing: true,
          );
        } finally {
          _openingPhotoViewer = false;
        }
        return;
      }
      await _openCoupleSpaceHub(theme);
    } finally {
      _openingCoViewFromPresence = false;
    }
  }

  /// 在「照片 / 拾光」Tab 活跃且伴侣发起同屏共看邀请时，于顶部浮现轻量可点击同屏邀请胶囊；
  /// 在「相册」Tab 时不渲染，避免与 `CouplePresenceBouncyPill` 形成双层重影或重复 Key。
  Widget _buildNonAlbumCoViewInviteOverlay(
    AdaptivePhotoTheme theme, {
    required AppWindowSpec windowSpec,
    required bool useLeftRail,
  }) {
    if (_activeTab != HomeTab.timeline && _activeTab != HomeTab.moments) {
      return const SizedBox.shrink();
    }
    final EdgeInsets mediaPad = MediaQuery.paddingOf(context);
    final double topOffset =
        mediaPad.top + (windowSpec.isCompactHeight ? 6.0 : 10.0);
    final double leftOffset = (useLeftRail ? 0.0 : mediaPad.left) + 16.0;
    final double rightOffset = mediaPad.right + 16.0;
    final pack = theme.pack;
    final Color surfaceBg = theme.glassFillElevated;
    final Color primaryFg = theme.textPrimary;
    final Color ctaBg = theme.controlActiveBg;
    final Color ctaFg = theme.controlActiveFg;
    final Color dotColor = theme.successColor;
    final Color borderColor = theme.cardBorderColor;
    final List<BoxShadow> shadows = pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : theme.opticalCardShadows(compact: true);

    return Positioned(
      top: topOffset,
      left: leftOffset,
      right: rightOffset,
      child: AnimatedBuilder(
        animation: _coViewCoupleListenable,
        builder: (context, _) {
          final coupleStore = _activeCoupleSpaceStore;
          final coView = coupleStore?.coViewState;
          final bool hasPartnerCoViewInvite =
              coupleStore != null &&
              coupleStore.isPaired &&
              coView != null &&
              coView.isFollowing &&
              coView.activePhotoId.isNotEmpty &&
              coView.leaderDeviceId != coupleStore.myDeviceId;
          final bool canRenderCoViewInvite =
              TopDynamicStatusCoordinator.canShowCoViewInvite(
                toastVisible: GlassToast.isVisibleNotifier.value,
                importVisible:
                    BackgroundImportCoordinator.instance.state.isVisible,
                hasInvite: hasPartnerCoViewInvite,
              );
          if (!canRenderCoViewInvite || coupleStore == null || coView == null) {
            return const SizedBox.shrink();
          }
          final String rawPartner =
              coupleStore.space.partner?.displayName.trim() ?? '';
          final String partnerName = rawPartner.isNotEmpty ? rawPartner : 'Ta';
          String? albumTitle;
          if (coView.activeAlbumId.isNotEmpty) {
            final localTitle = widget.libraryStore
                .albumById(coView.activeAlbumId)
                ?.title
                .trim();
            if (localTitle != null && localTitle.isNotEmpty) {
              albumTitle = localTitle;
            } else {
              final metaTitle = coupleStore
                  .space
                  .albumMetas[coView.activeAlbumId]
                  ?.title
                  .trim();
              if (metaTitle != null && metaTitle.isNotEmpty) {
                albumTitle = metaTitle;
              }
            }
          }
          final String inviteText = albumTitle != null
              ? '$partnerName 邀请你同屏翻看《$albumTitle》'
              : '$partnerName 邀请你一起翻相册';

          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420.0),
              child: MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.2,
                child: KeyedSubtree(
                  key: const Key('home_co_view_invite_banner'),
                  child: Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: '$inviteText，轻点加入同屏',
                    child: SpringPressable(
                      key: const Key('home_co_view_invite_join_btn'),
                      onTap: () => unawaited(_joinPartnerCoView(coView, theme)),
                      borderRadius: 999.0,
                      rippleColor: theme.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44.0),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999.0),
                            color: surfaceBg,
                            border: Border.all(
                              color: borderColor,
                              width: pack.cardBorderWidth,
                            ),
                            boxShadow: shadows,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(14, 7, 8, 7),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Container(
                                  width: 8.0,
                                  height: 8.0,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: dotColor,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    inviteText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      fontSize: 12.2,
                                      fontWeight: FontWeight.w500,
                                      color: primaryFg,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999.0),
                                    color: ctaBg,
                                  ),
                                  child: Text(
                                    '加入同屏',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: ThemeTypography.metaStyle(
                                      fontSize: 11.2,
                                      fontWeight: FontWeight.w600,
                                      color: ctaFg,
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
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget? _buildCouplePresencePill(
    AdaptivePhotoTheme theme, {
    required CouplePresencePresentationMode mode,
    bool requirePairedNow = true,
  }) {
    final coupleStore = _activeCoupleSpaceStore;
    if (coupleStore == null) {
      return null;
    }
    if (requirePairedNow && !coupleStore.isPaired) {
      return null;
    }
    return CouplePresenceBouncyPill(
      theme: theme,
      coupleSpaceStore: coupleStore,
      mode: mode,
      controller: _presencePillController,
      albumTitleResolver: (albumId) =>
          widget.libraryStore.albumById(albumId)?.title,
      onCoViewTap: () => unawaited(_handlePresenceCoViewTap(theme)),
      onOpenActivityFeed: () => unawaited(_openCoupleActivityFeed(theme)),
      onOpenCoupleSpace: () => unawaited(_openCoupleSpaceHub(theme)),
    );
  }

  @override
  Widget build(BuildContext context) {
    // V9.0-M1 细粒度重建隔离：默认顶层壳体仅订阅 libraryStore，
    // 彻底阻断看图/单卡点心导致的整个首页 Shell 与非相关 Tab 重建；
    // 仅当「照片」Tab 处于「心动/悄悄话」筛选激活时叠加订阅 interactionStore 以保持顶层多选/返回态同步。
    final bool needsTopInteractionScope =
        _activeTab == HomeTab.timeline &&
        (_timelineFilter == TimelineFilter.hearts ||
            _timelineFilter == TimelineFilter.whispers);
    return AnimatedBuilder(
      animation: needsTopInteractionScope
          ? _shellCombinedListenable
          : _shellBaseListenable,
      builder: (context, _) {
        final store = widget.libraryStore;
        final tabs = _categoryTabs(store);
        final String effectiveCategory =
            tabs.contains(_selectedCategory) ? _selectedCategory : '全部';

        final allEntries = store.allPhotoEntries();
        final List<LibraryPhotoEntry> activeTimelineEntries =
            _activeTab == HomeTab.timeline
                ? _filteredTimelineEntries(allEntries)
                : const <LibraryPhotoEntry>[];
        final bool effectiveTimelineSelecting =
            _activeTab == HomeTab.timeline &&
            _isTimelineSelecting &&
            activeTimelineEntries.isNotEmpty;
        if (_activeTab == HomeTab.timeline &&
            _isTimelineSelecting &&
            activeTimelineEntries.isEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            if (_isTimelineSelecting) {
              setState(() {
                _isTimelineSelecting = false;
                _selectedCompositeKeys.clear();
              });
            }
          });
        }
        final resolvedTargetTheme = _resolveCurrentTheme(activeTimelineEntries);
        const tilt = Offset.zero;
        final safeBottom = MediaQuery.paddingOf(context).bottom;
        final windowSpec = AppWindowSpec.of(context);
        final bool useLeftRail = windowSpec.useLeftNavRail;
        final bool plusMenuAllowed =
            !windowSpec.isTabletDevice && !effectiveTimelineSelecting;
        if (_plusMenuExpanded.value && !plusMenuAllowed) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _plusMenuExpanded.value) {
              _plusMenuExpanded.value = false;
            }
          });
        }

        return Theme(
          data: _materialThemeFor(resolvedTargetTheme),
          child: AdaptiveThemeTransition(
          theme: resolvedTargetTheme,
          builder: (context, theme) {
            final Widget tabStage = KeepAliveTabStage<HomeTab>(
              key: _tabStageKey,
              values: HomeTab.values,
              activeTab: _activeTab,
              tabBuilder: (context, tab, isActive) {
                return switch (tab) {
                  HomeTab.albums => _HomeAlbumsTabView(
                    tabs: tabs,
                    selectedCategory: effectiveCategory,
                    categoryPageValue: _categoryPageValue,
                    theme: theme,
                    atmosphere: store.themeAtmosphere,
                    coupleListenable: _railCoupleListenable,
                    coupleLabelBuilder: () => _resolveDisplayProfileLabel(store),
                    isCouplePairedBuilder: () => _isCouplePaired,
                    togetherDays: store.togetherDays,
                    albumCount: store.albums.length,
                    totalPhotoCount: allEntries.length,
                    compactLandscape: useLeftRail,
                    couplePresenceHeaderSlotBuilder: useLeftRail
                        ? () => _buildCouplePresencePill(
                            theme,
                            mode: CouplePresencePresentationMode
                                .headerSlotPopover,
                          )
                        : null,
                    onSearchTap: () => _openSearchSheet(theme),
                    onAtmosphereTap: () => _openThemePaletteSheet(theme),
                    onSettingsTap: () => _openSettingsSheet(theme),
                    onVaultSecretTrigger: () => _openVaultEntry(theme),
                    onHeaderTap: () => _scrollActiveTabToTop(HomeTab.albums),
                    statusBanner: _buildSystemStatusBanners(
                      theme,
                      windowSpec: windowSpec,
                    ),
                    onCoupleProfileTap: () => _openCoupleAnniversaryHub(
                      theme,
                      initialTab: CoupleHubTab.profile,
                    ),
                    onSelectCategory: (cat) => _selectCategoryTab(cat),
                    onLongPressCategory: (cat) =>
                        _showCategoryContextMenu(cat, theme),
                    onAddCategoryTap: () {
                      _collapseTransientHomeOverlays();
                      showCategoryManagerSheet(
                        context,
                        libraryStore: store,
                        theme: theme,
                        onCategoryRenamed: (oldName, newName) {
                          if ((_selectedCategory == oldName ||
                                  _selectedCategory == newName) &&
                              mounted) {
                            setState(() => _selectedCategory = newName);
                          }
                        },
                      );
                    },
                    onPageCategoryChanged: (cat) {
                      if (_selectedCategory != cat) {
                        setState(() => _selectedCategory = cat);
                      }
                    },
                    pageBuilder: (ctx, category) => _buildCategoryGalleryPage(
                      ctx,
                      category: category,
                      theme: theme,
                      tilt: tilt,
                      safeBottom: safeBottom,
                    ),
                  ),
                  HomeTab.moments => HomeMomentsTab(
                    theme: theme,
                    libraryStore: store,
                    interactionStore: widget.interactionStore,
                    ritualsStore: _effectiveRitualsStore,
                    coupleSpaceStore: _activeCoupleSpaceStore,
                    onOpenCoupleActivityFeed: () =>
                        unawaited(_openCoupleActivityFeed(theme)),
                    safeBottom: safeBottom,
                    scrollToTopSignal: _momentsScrollToTopSignal,
                    onOpenPhotoEntries: (entries, index) =>
                        _openPhotoEntriesViewer(
                          entries,
                          index,
                          resolveRect: null,
                        ),
                    onPlayDayEntries: _playDayMemories,
                    onOpenTheaterHub: _openMomentsTheaterHub,
                    onOpenWidgetStudio: () => _openWidgetStudio(theme),
                    onOpenBucketList: () {
                      _collapseTransientHomeOverlays();
                      openLoveBucketListPage(
                        context,
                        theme: theme,
                        libraryStore: store,
                        interactionStore: widget.interactionStore,
                        ritualsStore: _effectiveRitualsStore,
                        coupleSpaceStore: _activeCoupleSpaceStore,
                      );
                    },
                    onOpenFootprintAndAnnual: () {
                      _collapseTransientHomeOverlays();
                      openFootprintAndAnnualPage(
                        context,
                        theme: theme,
                        libraryStore: store,
                        interactionStore: widget.interactionStore,
                        ritualsStore: _effectiveRitualsStore,
                        coupleSpaceStore: _activeCoupleSpaceStore,
                      );
                    },
                    onOpenTimeCapsules: () => _openTimeCapsules(theme),
                    onOpenMilestones: _openMilestones,
                    onTapDayCapsule: (capsule) =>
                        _handleTapMomentsDayCapsule(theme, capsule),
                    onOpenAnniversaries: () => _openCoupleAnniversaryHub(
                      theme,
                      initialTab: CoupleHubTab.anniversaries,
                    ),
                    onScrollDelta: _handleScrollDelta,
                  ),
                  HomeTab.timeline => _buildTimelineTabBody(
                    theme: theme,
                    allEntries: allEntries,
                    safeBottom: safeBottom,
                    isActive: isActive,
                  ),
                };
              },
            );

            final Widget selectionBar = HomeTimelineSelectionBar(
              theme: theme,
              selectedCount: _selectedCompositeKeys.length,
              onCollagePressed: () =>
                  _collageSelectedTimelinePhotos(allEntries, theme),
              onComparePressed: () =>
                  _compareSelectedTimelinePhotos(allEntries, theme),
              onBatchEditPressed: () =>
                  _batchEditSelectedTimelinePhotos(allEntries, theme),
              onMovePressed: () =>
                  _moveSelectedTimelinePhotos(allEntries, theme),
              onMoveToVaultPressed: () =>
                  _moveSelectedTimelinePhotosToVault(allEntries, theme),
              onDeletePressed: () =>
                  _deleteSelectedTimelinePhotos(allEntries, theme),
            );

            final Widget shellBody = AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: theme.statusBarIconBrightness,
            statusBarBrightness:
                theme.isLight ? Brightness.light : Brightness.dark,
            systemNavigationBarColor: theme.surfacePrimary,
            systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
          ),
          child: Scaffold(
            backgroundColor: theme.canvasBase,
            body: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                Positioned.fill(
                  child: RepaintBoundary(
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        // V11.2 轻量背景过渡：彻底移除 Tab 切换时的 34 帧全屏 GLSL 重绘，改由静态渐变 + GPU 合成淡入淡出。
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: <Color>[
                                Color.lerp(
                                  theme.canvasBase,
                                  theme.surfaceSecondary,
                                  theme.isLight ? 0.35 : 0.28,
                                )!,
                                theme.canvasBase,
                              ],
                            ),
                          ),
                        ),
                        AnimatedOpacity(
                          duration: AppMotion.reduceMotionOf(context)
                              ? AppMotion.reducedMotionFade
                              : const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                          opacity: _activeTab == HomeTab.timeline ? 1.0 : 0.0,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: RadialGradient(
                                center: const Alignment(0.0, -0.82),
                                radius: 1.15,
                                colors: <Color>[
                                  theme.accent.withValues(
                                    alpha: theme.isLight ? 0.10 : 0.14,
                                  ),
                                  theme.surfaceSecondary.withValues(
                                    alpha: theme.isLight ? 0.08 : 0.10,
                                  ),
                                  Colors.transparent,
                                ],
                                stops: const <double>[0.0, 0.48, 1.0],
                              ),
                            ),
                          ),
                        ),
                        // 阳光叠层与材质层走平滑淡入淡出，彻底消除切 Tab 瞬间背景硬闪一下
                        AnimatedOpacity(
                          duration: AppMotion.reduceMotionOf(context)
                              ? AppMotion.reducedMotionFade
                              : const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                          opacity: _activeTab == HomeTab.albums ? 1.0 : 0.0,
                          child: Align(
                            alignment: Alignment.topCenter,
                            child: FractionallySizedBox(
                              widthFactor: 1.0,
                              heightFactor: 0.58,
                              child: DeskSunlightOverlay(
                                theme: theme,
                              ),
                            ),
                          ),
                        ),
                        AnimatedOpacity(
                          duration: AppMotion.reduceMotionOf(context)
                              ? AppMotion.reducedMotionFade
                              : const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                          opacity: _activeTab == HomeTab.timeline ? 1.0 : 0.0,
                          child: SurfaceTextureLayer(
                            theme: theme,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (useLeftRail)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      SafeArea(
                        right: false,
                        child: RepaintBoundary(
                          child: AnimatedBuilder(
                            animation: _railCoupleListenable,
                            builder: (context, _) {
                              final coupleStore = _activeCoupleSpaceStore;
                              return DeskFloatingNavRail(
                                theme: theme,
                                activeTab: _activeTab,
                                onSelectTab: _handleSelectHomeTab,
                                onPlusPressed: () =>
                                    _handleDockPlusPressed(theme),
                                onSearchTap: () => _openSearchSheet(theme),
                                onAtmosphereTap: () =>
                                    _openThemePaletteSheet(theme),
                                onSettingsTap: () => _openSettingsSheet(theme),
                                onClockAlbumTap: () =>
                                    _openTabletClockAlbum(theme),
                                onVaultSecretTrigger: () =>
                                    _openVaultEntry(theme),
                                onBrandTap: () =>
                                    _scrollActiveTabToTop(_activeTab),
                                onActiveTabDoubleTap: _scrollActiveTabToTop,
                                partnerOnline:
                                    coupleStore != null &&
                                    coupleStore.isPaired &&
                                    coupleStore.hasLiveConnectedPeer,
                                syncPendingCount:
                                    coupleStore?.pendingOfflineOpCount ?? 0,
                                hasPartnerUnboundNotice:
                                    coupleStore
                                        ?.hasUnreadPartnerUnboundNotice ==
                                    true,
                                suppressRedundantCouplePill:
                                    _activeTab == HomeTab.albums &&
                                    _isCouplePaired,
                                onCoupleSpaceTap: () =>
                                    _openCoupleSpaceHub(theme),
                              );
                            },
                          ),
                        ),
                      ),
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: <Widget>[
                            tabStage,
                            if (_activeTab != HomeTab.albums)
                              _buildNonAlbumCoViewInviteOverlay(
                                theme,
                                windowSpec: windowSpec,
                                useLeftRail: true,
                              ),
                            Positioned(
                              top: 0,
                              left: 0,
                              right: 0,
                              child: FloatingImportProgressPill(theme: theme),
                            ),
                            if (effectiveTimelineSelecting &&
                                _activeTab == HomeTab.timeline)
                              Positioned(
                                left: 18,
                                right: 18,
                                bottom: safeBottom + 14,
                                child: RepaintBoundary(child: selectionBar),
                              ),
                          ],
                        ),
                      ),
                    ],
                  )
                else ...<Widget>[
                  tabStage,
                  if (_activeTab != HomeTab.albums)
                    _buildNonAlbumCoViewInviteOverlay(
                      theme,
                      windowSpec: windowSpec,
                      useLeftRail: false,
                    ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: FloatingImportProgressPill(theme: theme),
                  ),
                  if (!windowSpec.isTabletDevice &&
                      !(effectiveTimelineSelecting &&
                          _activeTab == HomeTab.timeline))
                    Positioned.fill(
                      child: AnimatedBuilder(
                        animation: _plusPopoverListenable,
                        builder: (context, _) {
                          return HomePlusCreationPopover(
                            theme: theme,
                            expanded:
                                plusMenuAllowed && _plusMenuExpanded.value,
                            isCouplePaired: _isCouplePaired,
                            safeBottom: safeBottom,
                            onDismiss: _dismissPlusMenu,
                            onSelectAction: (action) => unawaited(
                              _handlePhonePlusActionSelected(action, theme),
                            ),
                          );
                        },
                      ),
                    ),
                  Positioned(
                    left: 18,
                    right: 18,
                    bottom: safeBottom + 14,
                    child: RepaintBoundary(
                      child: effectiveTimelineSelecting &&
                              _activeTab == HomeTab.timeline
                          ? selectionBar
                          : AnimatedBuilder(
                              animation: _dockStateListenable,
                              builder: (context, _) {
                                final bool expandedNow =
                                    plusMenuAllowed && _plusMenuExpanded.value;
                                return HomeFloatingDock(
                                  theme: theme,
                                  tilt: tilt,
                                  activeTab: _activeTab,
                                  dimmed: _dockDimmed.value && !expandedNow,
                                  plusMenuExpanded: expandedNow,
                                  onPlusPressed: () =>
                                      _handleDockPlusPressed(theme),
                                  onActiveTabDoubleTap: _scrollActiveTabToTop,
                                  onSelectTab: _handleSelectHomeTab,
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

            return AnimatedBuilder(
              animation: _popScopeListenable,
              child: shellBody,
              builder: (context, child) {
                final bool effectivePlusExpanded =
                    plusMenuAllowed && _plusMenuExpanded.value;
                final bool presenceExpanded = _presencePillController.isExpanded;
                final bool timelineSelecting =
                    _activeTab == HomeTab.timeline && effectiveTimelineSelecting;
                return PopScope(
                  canPop:
                      !effectivePlusExpanded &&
                      !presenceExpanded &&
                      !timelineSelecting,
                  onPopInvokedWithResult: (didPop, _) {
                    if (!didPop) {
                      if (_plusMenuExpanded.value) {
                        _plusMenuExpanded.value = false;
                        return;
                      }
                      if (_presencePillController.isExpanded) {
                        _presencePillController.collapse();
                        return;
                      }
                      if (_activeTab == HomeTab.timeline &&
                          _isTimelineSelecting) {
                        setState(() {
                          _isTimelineSelecting = false;
                          _selectedCompositeKeys.clear();
                        });
                      }
                    }
                  },
                  child: child!,
                );
              },
            );
        },
        ),
        );
      },
    );
  }

  Future<void> _handleResumePendingImports(AdaptivePhotoTheme theme) async {
    final service = MediaImportService.instance;
    List<MediaImportResult> pendingBatches = const <MediaImportResult>[];
    try {
      pendingBatches = await service.listPendingImports();
    } on PlatformException {
      pendingBatches = const <MediaImportResult>[];
    } on FormatException {
      pendingBatches = const <MediaImportResult>[];
    }
    if (!mounted) return;

    final store = widget.libraryStore;
    final activePaths = store.collectAllActiveMediaPaths();
    final seenPaths = <String>{};
    final unclaimedRecords = <ImportedPhotoRecord>[];
    final allOperationIds = <String>{};

    for (final batch in pendingBatches) {
      final batchOpId = batch.operationId?.trim();
      if (batchOpId != null && batchOpId.isNotEmpty) {
        allOperationIds.add(batchOpId);
      }
      for (final photo in batch.photos) {
        final opId = photo.operationId?.trim();
        if (opId != null && opId.isNotEmpty) {
          allOperationIds.add(opId);
        }
        final path = photo.path.trim();
        if (path.isEmpty ||
            activePaths.contains(path) ||
            !seenPaths.add(path)) {
          continue;
        }
        unclaimedRecords.add(photo);
      }
    }

    if (unclaimedRecords.isEmpty) {
      for (final opId in allOperationIds) {
        await service.acknowledgeImport(opId).catchError((Object _) => false);
      }
      await service.clearPendingImportFiles().catchError((Object _) => false);
      store.clearPendingImportFiles();
      if (!mounted) return;
      GlassToast.show(
        context,
        '未完成的导入暂存已自动清理',
        theme: theme,
        icon: Icons.check_circle_outline_rounded,
      );
      return;
    }

    String? targetAlbumId;
    if (store.albums.isEmpty) {
      final created = await showCreateOrEditAlbumSheet(
        context,
        libraryStore: store,
        theme: theme,
      );
      targetAlbumId = created?.albumId;
    } else if (store.albums.length == 1) {
      targetAlbumId = store.albums.first.albumId;
    } else {
      targetAlbumId = await showMovePhotosSheet(
        context,
        libraryStore: store,
        theme: theme,
      );
    }
    if (targetAlbumId == null || !mounted) return;

    await store.addPhotosToAlbum(targetAlbumId, unclaimedRecords);
    if (!mounted) return;
    final saved = await saveImportedPhotos(
      context,
      store,
      unclaimedRecords,
      theme: theme,
    );
    if (!saved || !mounted) return;

    final acknowledgedInSave = unclaimedRecords
        .map((photo) => photo.operationId)
        .nonNulls
        .toSet();
    for (final opId in allOperationIds) {
      if (!acknowledgedInSave.contains(opId)) {
        await service.acknowledgeImport(opId).catchError((Object _) => false);
      }
    }
    await service.clearPendingImportFiles().catchError((Object _) => false);
    store.clearPendingImportFiles();
    if (!mounted) return;
    V3HapticsBridge.trigger('heart_bloom');
    GlassToast.show(
      context,
      '已恢复导入 ${unclaimedRecords.length} 张照片',
      theme: theme,
      icon: Icons.check_circle_outline_rounded,
    );
  }

  Widget _buildSystemStatusBanners(
    AdaptivePhotoTheme theme, {
    required AppWindowSpec windowSpec,
  }) {
    final CouplePresencePresentationMode presenceMode =
        (windowSpec.isPhoneLandscape ||
            (!windowSpec.isTabletDevice && windowSpec.isCompactHeight))
        ? CouplePresencePresentationMode.compactOverlayBelow
        : CouplePresencePresentationMode.inlineExpand;
    // CouplePresenceBouncyPill 内部自带单层 AnimatedBuilder(store)，未配对时返回 0px SizedBox.shrink()；
    // 这里移除冗余外层 AnimatedBuilder(coupleStore)，阻断双人同步心跳反复重建错误/导入横幅。
    final Widget? presencePill = !windowSpec.useLeftNavRail
        ? _buildCouplePresencePill(
            theme,
            mode: presenceMode,
            requirePairedNow: false,
          )
        : null;

    return ValueListenableBuilder<String?>(
      valueListenable: widget.libraryStore.lastPersistenceErrorNotifier,
      builder: (context, errorCode, _) {
        return ValueListenableBuilder<List<String>>(
          valueListenable: widget.libraryStore.pendingImportFilesNotifier,
          builder: (context, pendingFiles, _) {
            final hasError = errorCode != null && errorCode.trim().isNotEmpty;
            final hasPending = pendingFiles.isNotEmpty;
            if (!hasError && !hasPending) {
              return presencePill ?? const SizedBox.shrink();
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                ?presencePill,
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 2, 20, 6),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (hasError)
                        Container(
                          key: const Key('home_persistence_error_banner'),
                          margin: EdgeInsets.only(
                            bottom: hasPending ? 6 : 0,
                          ),
                          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            color: theme.dangerColor.withValues(
                              alpha: theme.isLight ? 0.10 : 0.18,
                            ),
                            border: Border.all(
                              color: theme.dangerColor.withValues(alpha: 0.40),
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Row(
                            children: <Widget>[
                              Icon(
                                Icons.warning_amber_rounded,
                                size: 16,
                                color: theme.dangerColor,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  DiagnosticLogService.describeStructuredError(
                                    errorCode,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.secondaryMetaStyle.copyWith(
                                    fontSize: 11.8,
                                    color: theme.textPrimary,
                                  ),
                                ),
                              ),
                              Semantics(
                                button: true,
                                excludeSemantics: true,
                                label: '关闭错误提示',
                                child: GestureDetector(
                                  key: const Key(
                                    'home_persistence_error_dismiss_btn',
                                  ),
                                  behavior: HitTestBehavior.opaque,
                                  onTap: widget
                                      .libraryStore
                                      .clearPersistenceError,
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minWidth: 44,
                                      minHeight: 44,
                                    ),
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
                      if (hasPending)
                        Container(
                          key: const Key('home_pending_imports_banner'),
                          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            color: theme.accent.withValues(
                              alpha: theme.isLight ? 0.10 : 0.16,
                            ),
                            border: Border.all(
                              color: theme.accent.withValues(alpha: 0.35),
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Row(
                            children: <Widget>[
                              Icon(
                                Icons.history_rounded,
                                size: 16,
                                color: theme.accent,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '检测到 ${pendingFiles.length} 个未完成的导入暂存文件',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.secondaryMetaStyle.copyWith(
                                    fontSize: 11.8,
                                    color: theme.textPrimary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              SpringPressable(
                                key: const Key(
                                  'home_pending_imports_resume_btn',
                                ),
                                onTap: () => _handleResumePendingImports(theme),
                                borderRadius: 999,
                                rippleColor: theme.accent,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    color: theme.accent,
                                  ),
                                  child: Text(
                                    '继续',
                                    style: AppTheme.secondaryMetaStyle.copyWith(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: theme.onAccent,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              Semantics(
                                button: true,
                                label: '忽略未完成导入',
                                child: GestureDetector(
                                  key: const Key(
                                    'home_pending_imports_dismiss_btn',
                                  ),
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () {
                                    widget.libraryStore
                                        .clearPendingImportFiles();
                                    unawaited(
                                      MediaImportService.instance
                                          .clearPendingImportFiles()
                                          .catchError((Object _) => false),
                                    );
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.all(5),
                                    child: Icon(
                                      Icons.close_rounded,
                                      size: 15,
                                      color: theme.textSecondary,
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
              ],
            );
          },
        );
      },
    );
  }

  static final ValueNotifier<int> _inertListenable = ValueNotifier<int>(0);

  /// 「照片」Tab 局部作用域构建：始终保持固定 Widget 树深度避免切换筛选时重挂载 `HomeTimelineView`，
  /// 仅在激活且处于「心动 / 悄悄话」筛选时才订阅 `interactionStore`，其余状态绑定静态空 Listenable 零重建。
  Widget _buildTimelineTabBody({
    required AdaptivePhotoTheme theme,
    required List<LibraryPhotoEntry> allEntries,
    required double safeBottom,
    required bool isActive,
  }) {
    final bool needsInteractionScope =
        isActive &&
        (_timelineFilter == TimelineFilter.hearts ||
            _timelineFilter == TimelineFilter.whispers);
    return AnimatedBuilder(
      animation: needsInteractionScope
          ? widget.interactionStore
          : _inertListenable,
      builder: (context, _) {
        final filteredTimeline = _filteredTimelineEntries(allEntries);
        final bool effectiveSelecting =
            isActive && _isTimelineSelecting && filteredTimeline.isNotEmpty;
        return ValueListenableBuilder<int>(
          valueListenable: _gridColumnsNotifier,
          builder: (context, gridColumns, _) => HomeTimelineView(
            scrollController: _timelineScrollController,
            theme: theme,
            interactionStore: widget.interactionStore,
            filteredEntries: filteredTimeline,
            entriesForFilter: (filter) => _filteredTimelineEntries(
              allEntries,
              filterOverride: filter,
            ),
            gridColumns: gridColumns,
            pinchSoundEnabled: widget.libraryStore.pinchDetentSoundEnabled,
            isCouplePaired: _activeCoupleSpaceStore?.isPaired == true,
            timelineFilter: _timelineFilter,
            isSelecting: effectiveSelecting,
            selectedCompositeKeys: _selectedCompositeKeys,
            onSetSelectEntry: (compositeKey, selected) {
              setState(() {
                if (selected) {
                  _selectedCompositeKeys.add(compositeKey);
                } else {
                  _selectedCompositeKeys.remove(compositeKey);
                }
              });
            },
            hiddenSourcePhotoId: _hiddenSourcePhotoId,
            safeBottom: safeBottom,
            compositeKeyFor: _compositeKey,
            onScrollMetricsChanged: _handleScrollDelta,
            onGridColumnsChanged: (cols) {
              if (_gridColumnsNotifier.value != cols) {
                _gridColumnsNotifier.value = cols;
              }
            },
            onToggleSelecting: () => setState(() {
              if (!_isTimelineSelecting && filteredTimeline.isEmpty) {
                return;
              }
              _isTimelineSelecting = !_isTimelineSelecting;
              if (!_isTimelineSelecting) {
                _selectedCompositeKeys.clear();
              }
            }),
            onFilterChanged: (filter) => setState(() {
              _timelineFilter = filter;
              _selectedCompositeKeys.clear();
              if (_filteredTimelineEntries(allEntries).isEmpty) {
                _isTimelineSelecting = false;
              }
            }),
            onEmptyActionTap: () {
              if (_timelineFilter == TimelineFilter.all) {
                if (_isTimelineSelecting) {
                  setState(() {
                    _isTimelineSelecting = false;
                    _selectedCompositeKeys.clear();
                  });
                }
                _handleQuickImportFromTimeline(theme);
              } else {
                setState(() {
                  _timelineFilter = TimelineFilter.all;
                  _isTimelineSelecting = false;
                  _selectedCompositeKeys.clear();
                });
              }
            },
            onToggleSelectEntry: (cKey, selected) => setState(() {
              if (selected) {
                _selectedCompositeKeys.remove(cKey);
              } else {
                _selectedCompositeKeys.add(cKey);
              }
            }),
            onStartSelectEntry: (cKey) => setState(() {
              _isTimelineSelecting = true;
              _selectedCompositeKeys.add(cKey);
            }),
            onOpenPhotoWithRect: (entries, index, resolveRect) =>
                _openPhotoEntriesViewer(
              entries,
              index,
              resolveRect: resolveRect,
            ),
            onOpenPhotoWithProvider:
                (entries, index, resolveRect, initialProvider) =>
                    _openPhotoEntriesViewer(
                      entries,
                      index,
                      resolveRect: resolveRect,
                      initialProvider: initialProvider,
                    ),
          ),
        );
      },
    );
  }

  Set<String> _collectHiddenPhotoIdsForSmartSuggestions() {
    final CoupleSpaceStore? space = _activeCoupleSpaceStore;
    if (space == null) return const <String>{};
    final String myId = space.myMemberId.trim();
    if (myId.isEmpty) return const <String>{};
    final hidden = <String>{};
    for (final record in space.mergeEngine.photos.values) {
      if (record.hiddenByMemberIds.contains(myId)) {
        if (record.photoId.isNotEmpty) {
          hidden.add(record.photoId);
        }
        hidden.addAll(record.aliasPhotoIds);
      }
    }
    return hidden;
  }

  Future<void> _handleAcceptSmartAlbumSuggestion(
    SmartAlbumSuggestion suggestion,
    bool shareWithPartner,
    AdaptivePhotoTheme theme,
  ) async {
    if (_createAlbumBusy) return;
    _createAlbumBusy = true;
    try {
      final freshSuggestion = SmartTripClusterService.detectTopSuggestion(
        libraryStore: widget.libraryStore,
        dismissedClusterIds: widget.libraryStore.dismissedSmartClusterIds,
        hiddenPhotoIds: _collectHiddenPhotoIdsForSmartSuggestions(),
      );
      if (freshSuggestion?.clusterId != suggestion.clusterId) return;
      final clonedPhotos = SmartTripClusterService.buildClonedPhotosForNewAlbum(
        freshSuggestion!.entries,
        albumSeed: suggestion.clusterId,
      );
      if (clonedPhotos.isEmpty) return;
      final isPaired = _isCouplePaired;
      final bridge = widget.coupleLibraryBridge;
      final shouldShare = isPaired && bridge != null && shareWithPartner;
      final created = await widget.libraryStore.createAlbumAndFlush(
        title: suggestion.title,
        subtitle: suggestion.subtitle,
        category: suggestion.suggestedCategory,
        initialPhotos: clonedPhotos,
        emitSyncEvent: !isPaired,
      );
      widget.libraryStore.dismissSmartCluster(suggestion.clusterId);
      if (isPaired) {
        if (bridge != null) {
          await bridge.setAlbumIsolation(
            albumId: created.albumId,
            layer: shouldShare
                ? SpaceIsolationLayer.shared
                : SpaceIsolationLayer.personal,
          );
        }
      }
      if (!mounted) return;
      V3HapticsBridge.trigger('heart_bloom');
      GlassToast.show(
        context,
        shouldShare
            ? '已一键建好《${created.title}》（${created.photos.length} 张）并共享给 TA'
            : '已一键建好《${created.title}》（${created.photos.length} 张）',
        theme: theme,
        icon: Icons.auto_stories_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '智能建册保存失败，请检查存储空间后重试',
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      _createAlbumBusy = false;
    }
  }

  Widget _buildCategoryGalleryPage(
    BuildContext context, {
    required String category,
    required AdaptivePhotoTheme theme,
    required Offset tilt,
    required double safeBottom,
  }) {
    final store = widget.libraryStore;
    final filteredAlbums = store.albumsForCategory(category);
    final today = DateTime.now();
    final capsule = category == '全部'
        ? store.resolveTodayCapsule(
            now: today,
            heartCountFor: widget.interactionStore.heartCountFor,
            whisperCountFor: (p) =>
                widget.interactionStore.whispersFor(p).length,
            interactionRevision: widget.interactionStore.revision,
          )
        : null;
    final capsuleDismissed =
        capsule != null && store.isCapsuleDismissedOn(today);
    final motionEntries = category == '全部' && store.motionPhotoCount > 0
        ? store.allMotionPhotoEntries()
        : const <LibraryPhotoEntry>[];
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final SmartAlbumSuggestion? smartSuggestion = category == '全部'
        ? SmartTripClusterService.detectTopSuggestion(
            libraryStore: store,
            dismissedClusterIds: store.dismissedSmartClusterIds,
            hiddenPhotoIds: _collectHiddenPhotoIdsForSmartSuggestions(),
          )
        : null;
    final Widget? smartSuggestionWidget = smartSuggestion == null
        ? null
        : SmartAlbumSuggestionCard(
            suggestion: smartSuggestion,
            theme: theme,
            isPaired: _isCouplePaired,
            dpr: dpr,
            onDismiss: () {
              V3HapticsBridge.trigger('light_tap');
              store.dismissSmartCluster(smartSuggestion.clusterId);
            },
            onCreateAlbum: (suggestion, shareWithPartner) {
              unawaited(
                _handleAcceptSmartAlbumSuggestion(
                  suggestion,
                  shareWithPartner,
                  theme,
                ),
              );
            },
          );

    final Widget? capsuleWidget = capsule == null
        ? null
        : HomeMemoriesCapsule(
            payload: capsule,
            dismissed: capsuleDismissed,
            theme: theme,
            screenWidth: screenWidth,
            dpr: dpr,
            onTapCard: () {
              if (capsule.entries.isNotEmpty) {
                _openPhotoEntriesViewer(capsule.entries, 0, resolveRect: null);
              }
            },
            onPlayTap: () => _playCapsuleMemory(capsule),
            onDismissTap: () {
              V3HapticsBridge.trigger('light_tap');
              store.dismissCapsuleForDate(today);
            },
            onExpandTap: () {
              V3HapticsBridge.trigger('light_tap');
              store.expandCapsule();
            },
          );

    return DeskHomeCategoryPage(
      category: category,
      libraryStore: store,
      filteredAlbums: filteredAlbums,
      availableCategories: store.categories,
      isPageActive:
          _activeTab == HomeTab.albums && category == _selectedCategory,
      theme: theme,
      themeId: _effectiveThemeId(store),
      ambientTintEnabled: store.ambientTintEnabled,
      recentlyAddedAlbumId: store.recentlyAddedAlbumId,
      tilt: tilt,
      safeBottom: safeBottom,
      coupleLabel: _resolveDisplayProfileLabel(store),
      coupleSignature: store.coupleSignature,
      togetherDays: store.togetherDays,
      nextMilestoneSummary: store.nextMilestoneSummary,
      nearestAnniversary: store.nearestAnniversary,
      anniversaryCount: store.anniversaries.length,
      capsule: capsule,
      capsuleDismissed: capsuleDismissed,
      capsuleWidget: capsuleWidget,
      smartSuggestionWidget: smartSuggestionWidget,
      motionEntries: motionEntries,
      onOpenAlbum: _openAlbum,
      onLongPressAlbum: _showAlbumContextMenu,
      onCreateAlbum: () => _handleCreateAlbum(theme),
      onSelectCategory: _selectCategoryTab,
      onBrowseCategoryPhotos: (entries) {
        if (entries.isNotEmpty) {
          _openPhotoEntriesViewer(entries, 0, resolveRect: null);
        }
      },
      onHighlightNewConsumed: store.clearRecentlyAddedMarkers,
      onFocusedAlbumChanged: (albumId) {
        if (category == _selectedCategory) {
          _focusedAlbumId = albumId;
        }
      },
      onCoupleProfileTap: () => _openCoupleAnniversaryHub(
        theme,
        initialTab: CoupleHubTab.anniversaries,
      ),
      onOpenMotionMoments: _openMotionMoments,
      onCapsuleQuickTap: () {
        if (capsule == null) return;
        if (capsuleDismissed) {
          V3HapticsBridge.trigger('light_tap');
          store.expandCapsule();
        } else if (capsule.entries.isNotEmpty) {
          _openPhotoEntriesViewer(capsule.entries, 0, resolveRect: null);
        } else {
          _openCoupleAnniversaryHub(
            theme,
            initialTab: CoupleHubTab.anniversaries,
          );
        }
      },
      onScrollDelta: _handleScrollDelta,
      scrollToTopSignal: _albumsScrollToTopSignal,
      cardSoundEnabled: store.pinchDetentSoundEnabled,
    );
  }
}

/// 独立持有一份 [PageController] 与分类导航作用域的「相册」Tab 内容视图，
/// 避免 260ms `AnimatedSwitcher` 淡入淡出重叠期内出现重复 Key 或双 PageView 抢占同一控制器。
class _HomeAlbumsTabView extends StatefulWidget {
  const _HomeAlbumsTabView({
    required this.tabs,
    required this.selectedCategory,
    required this.categoryPageValue,
    required this.theme,
    required this.atmosphere,
    required this.coupleListenable,
    required this.coupleLabelBuilder,
    required this.isCouplePairedBuilder,
    required this.togetherDays,
    required this.albumCount,
    required this.totalPhotoCount,
    this.compactLandscape = false,
    this.couplePresenceHeaderSlotBuilder,
    required this.onSearchTap,
    required this.onAtmosphereTap,
    required this.onSettingsTap,
    this.onVaultSecretTrigger,
    this.onHeaderTap,
    this.statusBanner,
    required this.onCoupleProfileTap,
    required this.onSelectCategory,
    required this.onLongPressCategory,
    required this.onAddCategoryTap,
    required this.onPageCategoryChanged,
    required this.pageBuilder,
  });

  final List<String> tabs;
  final String selectedCategory;
  final ValueNotifier<double> categoryPageValue;
  final AdaptivePhotoTheme theme;
  final ThemeAtmosphere atmosphere;
  final Listenable coupleListenable;
  final String Function() coupleLabelBuilder;
  final bool Function() isCouplePairedBuilder;
  final int? togetherDays;
  final int albumCount;
  final int totalPhotoCount;
  final bool compactLandscape;
  final Widget? Function()? couplePresenceHeaderSlotBuilder;
  final VoidCallback onSearchTap;
  final VoidCallback onAtmosphereTap;
  final VoidCallback onSettingsTap;
  final VoidCallback? onVaultSecretTrigger;
  final VoidCallback? onHeaderTap;
  final Widget? statusBanner;
  final VoidCallback onCoupleProfileTap;
  final ValueChanged<String> onSelectCategory;
  final ValueChanged<String> onLongPressCategory;
  final VoidCallback onAddCategoryTap;
  final ValueChanged<String> onPageCategoryChanged;
  final Widget Function(BuildContext context, String category) pageBuilder;

  @override
  State<_HomeAlbumsTabView> createState() => _HomeAlbumsTabViewState();
}

class _HomeAlbumsTabViewState extends State<_HomeAlbumsTabView> {
  late final PageController _pageCtrl;
  int? _programmaticTargetPage;
  int _programmaticEpoch = 0;
  bool _isUserDragging = false;

  @override
  void initState() {
    super.initState();
    final initial = widget.tabs
        .indexOf(widget.selectedCategory)
        .clamp(0, widget.tabs.isEmpty ? 0 : widget.tabs.length - 1);
    widget.categoryPageValue.value = initial.toDouble();
    _pageCtrl = PageController(initialPage: initial);
    _pageCtrl.addListener(_onPageScroll);
  }

  @override
  void didUpdateWidget(covariant _HomeAlbumsTabView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final tabsChanged = !listEquals(oldWidget.tabs, widget.tabs);
    final categoryChanged =
        oldWidget.selectedCategory != widget.selectedCategory;
    if (!tabsChanged && !categoryChanged) return;

    final expectedIdx = widget.tabs.indexOf(widget.selectedCategory);
    if (expectedIdx < 0) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageCtrl.hasClients) return;
      final currentPage = _pageCtrl.position.haveDimensions
          ? (_pageCtrl.page ?? expectedIdx.toDouble()).round()
          : -1;

      if (tabsChanged || AppMotion.reduceMotionOf(context)) {
        _programmaticTargetPage = null;
        _programmaticEpoch += 1;
        final double currentPos = _pageCtrl.position.haveDimensions
            ? (_pageCtrl.page ?? -1.0)
            : -1.0;
        if ((currentPos - expectedIdx).abs() > 0.01) {
          _pageCtrl.jumpToPage(expectedIdx);
        }
        widget.categoryPageValue.value = expectedIdx.toDouble();
      } else if (currentPage == expectedIdx) {
        _programmaticTargetPage = null;
        _programmaticEpoch += 1;
        widget.categoryPageValue.value = expectedIdx.toDouble();
      } else {
        final int epoch = ++_programmaticEpoch;
        _programmaticTargetPage = expectedIdx;
        _pageCtrl
            .animateToPage(
              expectedIdx,
              duration: const Duration(milliseconds: 340),
              curve: Curves.easeOutCubic,
            )
            .whenComplete(() {
              if (mounted && _programmaticEpoch == epoch) {
                _programmaticTargetPage = null;
              }
            });
      }
    });
  }

  @override
  void dispose() {
    _programmaticTargetPage = null;
    _programmaticEpoch += 1;
    _pageCtrl
      ..removeListener(_onPageScroll)
      ..dispose();
    super.dispose();
  }

  void _onPageScroll() {
    if (!_pageCtrl.hasClients || !mounted) return;
    final page = _pageCtrl.page;
    if (page == null) return;
    if ((page - widget.categoryPageValue.value).abs() > 0.002) {
      widget.categoryPageValue.value = page;
    }
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = AppMotion.reduceMotionOf(context);
    return Column(
      key: const ValueKey<String>('home_albums_tab'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AnimatedBuilder(
          animation: widget.coupleListenable,
          builder: (context, _) => HomeMagazineHeader(
            theme: widget.theme,
            atmosphere: widget.atmosphere,
            coupleLabel: widget.coupleLabelBuilder(),
            isCouplePaired: widget.isCouplePairedBuilder(),
            togetherDays: widget.togetherDays,
            albumCount: widget.albumCount,
            totalPhotoCount: widget.totalPhotoCount,
            compactLandscape: widget.compactLandscape,
            couplePresenceSlot: widget.couplePresenceHeaderSlotBuilder?.call(),
            onSearchTap: widget.onSearchTap,
            onAtmosphereTap: widget.onAtmosphereTap,
            onSettingsTap: widget.onSettingsTap,
            onVaultSecretTrigger: widget.onVaultSecretTrigger,
            onHeaderTap: widget.onHeaderTap,
            onCoupleProfileTap: widget.onCoupleProfileTap,
          ),
        ),
        if (widget.statusBanner != null) widget.statusBanner!,
        HomeCategoryTabBar(
          tabs: widget.tabs,
          categoryPageValue: widget.categoryPageValue,
          selectedCategory: widget.selectedCategory,
          theme: widget.theme,
          onSelectCategory: widget.onSelectCategory,
          onLongPressCategory: widget.onLongPressCategory,
          onAddCategoryTap: widget.onAddCategoryTap,
        ),
        const SizedBox(height: 6),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification.depth != 0) return false;
              if (notification is ScrollStartNotification &&
                  notification.dragDetails != null) {
                _isUserDragging = true;
                if (_programmaticTargetPage != null) {
                  _programmaticTargetPage = null;
                  _programmaticEpoch += 1;
                }
              } else if (notification is ScrollEndNotification) {
                _isUserDragging = false;
                if (_programmaticTargetPage == null &&
                    _pageCtrl.hasClients &&
                    _pageCtrl.position.haveDimensions &&
                    widget.tabs.isNotEmpty) {
                  final int settledIdx = (_pageCtrl.page ?? 0.0)
                      .round()
                      .clamp(0, widget.tabs.length - 1);
                  final String settledCat = widget.tabs[settledIdx];
                  if (widget.selectedCategory != settledCat) {
                    V3HapticsBridge.trigger('glass_switch');
                    widget.onPageCategoryChanged(settledCat);
                  }
                }
              }
              return false;
            },
            child: PageView.builder(
              controller: _pageCtrl,
              physics: const BouncingScrollPhysics(),
              itemCount: widget.tabs.length,
              onPageChanged: (idx) {
                if (idx < 0 || idx >= widget.tabs.length) return;
                if (_programmaticTargetPage != null) {
                  if (idx != _programmaticTargetPage) {
                    return;
                  }
                  _programmaticTargetPage = null;
                }
                // 手势横滑途中绝不触发整壳 setState，交由 ScrollEndNotification 落定后再提交状态。
                if (_isUserDragging) return;
                final cat = widget.tabs[idx];
                if (widget.selectedCategory != cat) {
                  V3HapticsBridge.trigger('glass_switch');
                  widget.onPageCategoryChanged(cat);
                }
              },
            itemBuilder: (context, index) {
              final category = widget.tabs[index];
              final pageChild = RepaintBoundary(
                key: ValueKey<String>('cat_page_$category'),
                child: widget.pageBuilder(context, category),
              );

              return AnimatedBuilder(
                animation: _pageCtrl,
                builder: (context, child) {
                  final double current = (!reduceMotion &&
                          _pageCtrl.hasClients &&
                          _pageCtrl.position.haveDimensions)
                      ? (_pageCtrl.page ?? widget.categoryPageValue.value)
                      : widget.categoryPageValue.value;
                  final double delta = reduceMotion ? 0.0 : (index - current);
                  final double absDelta = delta.abs().clamp(0.0, 1.0);
                  final double scale = reduceMotion ? 1.0 : (1.0 - absDelta * 0.038);
                  final double parallaxX = reduceMotion ? 0.0 : (-delta * 18.0);

                  return Transform.translate(
                    offset: Offset(parallaxX, 0),
                    child: Transform.scale(
                      scale: scale,
                      alignment: Alignment.center,
                      child: child,
                    ),
                  );
                },
                child: pageChild,
              );
            },
            ),
          ),
        ),
      ],
    );
  }
}

/// O(1) 懒查找缩略图 Provider 映射：
/// - 打开看图器瞬间不再 O(N) 遍历全库构造所有 `ImageProvider`；
/// - 优先精准返回被点击源卡片当前正在显示的 `seedProvider`（确保 100% 命中 `ImageCache`）；
/// - 仅当看图器滑动到其他照片请求占位图时才按 `photoId` 懒创建并缓存在本次会话中。
class _LazyPhotoThumbProviderMap extends MapBase<String, ImageProvider> {
  _LazyPhotoThumbProviderMap({
    required List<LibraryPhotoEntry> entries,
    required String seedPhotoId,
    required ImageProvider seedProvider,
    required ImageProvider Function(PhotoItem photo) resolveFallback,
  }) : this._internal(
         entries,
         seedPhotoId,
         seedProvider,
         resolveFallback,
       );

  _LazyPhotoThumbProviderMap._internal(
    this._entries,
    String seedPhotoId,
    ImageProvider seedProvider,
    this._resolveFallback,
  ) {
    _cache[seedPhotoId] = seedProvider;
  }

  final List<LibraryPhotoEntry> _entries;
  final ImageProvider Function(PhotoItem photo) _resolveFallback;
  final Map<String, ImageProvider> _cache = <String, ImageProvider>{};
  Map<String, PhotoItem>? _photoIndex;

  Map<String, PhotoItem> _ensurePhotoIndex() {
    final existing = _photoIndex;
    if (existing != null) return existing;
    final map = <String, PhotoItem>{};
    for (final entry in _entries) {
      map[entry.photo.id] = entry.photo;
    }
    _photoIndex = map;
    return map;
  }

  @override
  ImageProvider? operator [](Object? key) {
    if (key is! String) return null;
    final cached = _cache[key];
    if (cached != null) return cached;
    final photo = _ensurePhotoIndex()[key];
    if (photo == null) return null;
    final created = _resolveFallback(photo);
    _cache[key] = created;
    return created;
  }

  @override
  void operator []=(String key, ImageProvider value) {
    _cache[key] = value;
  }

  @override
  void clear() {
    _cache.clear();
  }

  @override
  Iterable<String> get keys => _cache.keys;

  @override
  ImageProvider? remove(Object? key) => _cache.remove(key);
}
