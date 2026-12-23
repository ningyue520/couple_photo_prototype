import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform, setEquals;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'models/album_model.dart';
import 'models/couple_space_model.dart';
import 'pages/home_shell_page.dart';
import 'pages/guest_showcase_viewer_page.dart';
import 'services/guest_showcase_lock_controller.dart';
import 'pages/viewer/viewer_display_controller.dart';
import 'services/album_library_store.dart';
import 'services/background_import_coordinator.dart';
import 'services/duplicate_photo_merge_service.dart';
import 'services/media_import_service.dart';
import 'services/memory_interaction_store.dart';
import 'services/offline_vision_service.dart';
import 'services/photo_warmup_service.dart';
import 'services/rituals_store.dart';
import 'services/startup_digest_service.dart';
import 'services/sync/couple_library_bridge.dart';
import 'services/sync/couple_space_store.dart';
import 'services/sync/couple_sync_protocol.dart';
import 'services/sync/lan_realtime_transport.dart';
import 'services/sync/media_reference_guard.dart';
import 'services/vault_store.dart';
import 'services/voice_note_service.dart';
import 'theme/app_motion.dart';
import 'theme/app_theme.dart';
import 'theme/app_window_spec.dart';
import 'theme/gallery_theme_pack.dart';
import 'theme/theme_typography.dart';
import 'utils/image_providers.dart';
import 'utils/render_perf_governor.dart';
import 'utils/scroll_aware_io_scheduler.dart';
import 'utils/shader_warmup_service.dart';
import 'widgets/app_responsive_stage.dart';
import 'widgets/intro_ritual_overlay.dart';

/// V10.0 日夜自适应冷启动占位底色（与原生 styles.xml / values-night/styles.xml 100% 一致，消灭冷启动黑闪）。
const Color kColdSplashLightBg = Color(0xFFFAF8F5);
const Color kColdSplashDarkBg = Color(0xFF141416);

const MethodChannel _systemUxChannel = MethodChannel(
  'couple_photo_prototype/system_ux',
);
const EventChannel _launchIntentsChannel = EventChannel(
  'couple_photo_prototype/launch_intents',
);

SystemUiOverlayStyle resolveInitialSystemUiStyle(Brightness brightness) {
  final bool isDark = brightness == Brightness.dark;
  final Color splashBg = isDark ? kColdSplashDarkBg : kColdSplashLightBg;
  final Brightness iconBrightness = isDark ? Brightness.light : Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: iconBrightness,
    statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
    systemNavigationBarColor: splashBg,
    systemNavigationBarIconBrightness: iconBrightness,
  );
}

void _applyTabletImageCacheBudgetIfNeeded() {
  if (!AppWindowSpec.detectTabletFromDispatcher()) return;
  final imageCache = PaintingBinding.instance.imageCache;
  const int tabletMinBytes = 200 * 1024 * 1024;
  const int tabletMinCount = 400;
  if (imageCache.maximumSizeBytes < tabletMinBytes) {
    imageCache.maximumSizeBytes = tabletMinBytes;
  }
  if (imageCache.maximumSize < tabletMinCount) {
    imageCache.maximumSize = tabletMinCount;
  }
}

/// Startup scan for pending native import journals and staging files.
/// Preserves unreadable/malformed/read-failed scan state without fabricating
/// photo paths or counts, and avoids clearing or polluting state during
/// concurrent background imports.
Future<void> scanPendingImportsForStartup({
  required AlbumLibraryStore libraryStore,
  RitualsStore? ritualsStore,
  MediaImportService? mediaImportService,
  BackgroundImportCoordinator? coordinator,
  bool Function()? isStillValid,
  bool allowIdleRescan = true,
}) async {
  final service = mediaImportService ?? MediaImportService.instance;
  final importCoordinator = coordinator ?? BackgroundImportCoordinator.instance;
  final restoreEpoch = importCoordinator.libraryRestoreEpoch;
  bool stillValid() =>
      !importCoordinator.isLibraryRestoreInProgress &&
      importCoordinator.libraryRestoreEpoch == restoreEpoch &&
      (isStillValid?.call() ?? true);

  if (!stillValid() ||
      !libraryStore.isLoaded ||
      libraryStore.loadFailed ||
      libraryStore.isStorageFrozen) {
    return;
  }

  var concurrentImportObserved = importCoordinator.hasActiveOrQueuedWork;
  void onCoordinatorChanged() {
    if (importCoordinator.hasActiveOrQueuedWork ||
        importCoordinator.state.isActive) {
      concurrentImportObserved = true;
    }
  }

  var scheduleIdleRescan = false;
  importCoordinator.stateListenable.addListener(onCoordinatorChanged);
  try {
    final activeMediaPaths = <String>{
      ...libraryStore.collectAllActiveMediaPaths(),
      ...?ritualsStore?.collectAllReferencedMediaPaths(),
    };
    final scan = await service.listPendingImportsDetailed();
    if (!stillValid()) return;
    final staging = await service.getPendingImportFilesDetailed();
    if (!stillValid()) return;

    final unclaimedPaths = <String>{};
    for (final batch in scan.batches) {
      for (final photo in batch.photos) {
        final path = photo.path.trim();
        if (path.isNotEmpty && !activeMediaPaths.contains(path)) {
          unclaimedPaths.add(path);
        }
      }
    }

    final unverifiedIssues = scan.malformedCount + scan.unreadableCount;
    final scanFailed = scan.readFailed || staging.readFailed;
    final hasConcurrentImport =
        concurrentImportObserved || importCoordinator.hasActiveOrQueuedWork;

    // During an active or newly started background import, do not surface
    // transient staging files as orphan leftovers and never dismiss existing notices.
    final nextBanner = PendingImportBannerState(
      stagingFiles: hasConcurrentImport ? const <String>[] : staging.files,
      recoverablePhotoCount: hasConcurrentImport ? 0 : unclaimedPaths.length,
      pendingConfirmation: !hasConcurrentImport &&
          scan.batches.isNotEmpty && unclaimedPaths.isEmpty,
      unverifiedIssueCount: unverifiedIssues,
      scanFailed: scanFailed,
      inProgressCount: hasConcurrentImport ? 0 : scan.inProgressCount,
    );

    if (nextBanner.hasPendingWork) {
      libraryStore.setPendingImportBannerState(nextBanner);
    } else if (!hasConcurrentImport &&
        scan.isVerifiedClean &&
        !staging.readFailed) {
      libraryStore.clearPendingImportFiles();
    }

    if (hasConcurrentImport && allowIdleRescan) {
      scheduleIdleRescan = true;
    }
  } finally {
    importCoordinator.stateListenable.removeListener(onCoordinatorChanged);
  }

  if (scheduleIdleRescan && stillValid()) {
    void triggerRescanIfIdle() {
      if (!stillValid()) return;
      unawaited(
        scanPendingImportsForStartup(
          libraryStore: libraryStore,
          ritualsStore: ritualsStore,
          mediaImportService: service,
          coordinator: importCoordinator,
          isStillValid: isStillValid,
          allowIdleRescan: false,
        ).catchError((Object _) {}),
      );
    }

    if (!importCoordinator.hasActiveOrQueuedWork &&
        !importCoordinator.state.isActive) {
      triggerRescanIfIdle();
      return;
    }

    late final VoidCallback onIdleListener;
    var scheduled = false;
    onIdleListener = () {
      if (!stillValid()) {
        importCoordinator.stateListenable.removeListener(onIdleListener);
        return;
      }
      final current = importCoordinator.state;
      if (!current.isActive && current.queuedTaskCount == 0 && !scheduled) {
        scheduled = true;
        scheduleMicrotask(() {
          if (!stillValid()) {
            importCoordinator.stateListenable.removeListener(onIdleListener);
            return;
          }
          if (!importCoordinator.hasActiveOrQueuedWork &&
              !importCoordinator.state.isActive) {
            importCoordinator.stateListenable.removeListener(onIdleListener);
            triggerRescanIfIdle();
          } else {
            scheduled = false;
          }
        });
      }
    };
    importCoordinator.stateListenable.addListener(onIdleListener);
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  PhotoWarmupService.configureImageCache();
  _applyTabletImageCacheBudgetIfNeeded();
  // V11.0 屏幕方向分治：平板（shortestSide >= 600dp）全应用原生解锁四向旋转，手机保持日常竖屏锁定。
  await ViewerDisplayController.applyAppDefaultOrientations();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  final Brightness initialBrightness =
      PlatformDispatcher.instance.platformBrightness;
  SystemChrome.setSystemUIOverlayStyle(
    resolveInitialSystemUiStyle(initialBrightness),
  );
  if (defaultTargetPlatform == TargetPlatform.android) {
    await GuestShowcaseLockController.instance.restore();
  }
  runApp(const AppViewportGuard(
    child: GuestShowcaseBoundary(child: CouplePhotoApp()),
  ));
}

/// 《与你同框》V10.0 全栈体验重塑主入口：
/// - 日夜自适应冷启动底色与状态栏图标，彻底消灭黑闪；
/// - 首装 / 纪念日当日首次 / 开启 `alwaysShowIntroRitual` 才播开场仪式，日常 0 秒瞬入画廊；
/// - 顶层多任务栏实时模糊防窥遮罩（暗室未锁定强制启用，普通态随 `privacyRecentsBlurEnabled` 生效）；
/// - 接入 `system_ux` 与 `launch_intents` 统一分发系统分享收图、桌面 App Shortcuts 与小组件单图 Deep-link。
class CouplePhotoApp extends StatefulWidget {
  const CouplePhotoApp({
    super.key,
    this.albumOverride,
    this.libraryStoreOverride,
    this.vaultStoreOverride,
    this.ritualsStoreOverride,
    this.coupleSpaceStoreOverride,
    this.skipIntro = false,
    this.maintenanceDelay = const Duration(seconds: 3),
    this.nowOverride,
    this.initialLaunchIntentOverride,
    this.launchIntentStreamOverride,
  });

  final AlbumModel? albumOverride;
  final AlbumLibraryStore? libraryStoreOverride;
  final VaultStore? vaultStoreOverride;
  final RitualsStore? ritualsStoreOverride;
  final CoupleSpaceStore? coupleSpaceStoreOverride;
  final bool skipIntro;
  final Duration maintenanceDelay;

  /// 测试用当前时间覆盖（用于确定性验证纪念日当日首次开场仪式）。
  final DateTime? nowOverride;

  /// 测试用冷启动待处理原生生态意图覆盖。
  final Map<String, dynamic>? initialLaunchIntentOverride;

  /// 测试用热启动原生生态意图事件流覆盖。
  final Stream<Map<String, dynamic>>? launchIntentStreamOverride;

  @override
  State<CouplePhotoApp> createState() => _CouplePhotoAppState();
}

class _CouplePhotoAppState extends State<CouplePhotoApp>
    with WidgetsBindingObserver {
  late final MemoryInteractionStore _interactionStore;
  late final AlbumLibraryStore _libraryStore;
  late final VaultStore _vaultStore;
  bool _vaultWasOpen = false;

  void _onVaultPrivacyChange() {
    final open = _vaultStore.isUnlocked;
    if (open && !_vaultWasOpen) unawaited(RecentMemorySearches.clear());
    _vaultWasOpen = open;
  }

  late final RitualsStore _ritualsStore;
  late final CoupleSpaceStore _coupleSpaceStore;
  CoupleLibraryBridge? _coupleLibraryBridge;
  late final Map<SyncTransportKind, CoupleSyncTransport Function()>
  _syncTransportFactories;
  late final bool _ownsLibraryStore;
  late final bool _ownsVaultStore;
  late final bool _ownsRitualsStore;
  late final bool _ownsCoupleSpaceStore;
  late Future<void> _initFuture;
  Future<void>? _vaultReconcileFuture;
  Future<void>? _coupleSpaceLoadFuture;
  Timer? _maintenanceTimer;
  Timer? _widgetSyncDebounceTimer;
  StreamSubscription<Object?>? _launchIntentSub;
  final ValueNotifier<Map<String, dynamic>?> _pendingLaunchIntent =
      ValueNotifier<Map<String, dynamic>?>(null);
  bool _introFinished = false;
  bool _storesLoaded = false;
  bool _maintenanceRunning = false;
  bool _maintenanceCompleted = false;
  bool _disposed = false;
  Map<String, int> _widgetAlbumCounts = {};
  int _widgetPrivacyRevision = -1;
  Set<String> _widgetExcludedIds = const {};
  int _lastSyncedLibraryRevision = -1;
  int _lastSyncedPreferencesRevision = -1;
  String? _lastWidgetDeliveryPath;
  int _dirtyVisionLibraryRevision = -1;
  int _indexedVisionLibraryRevision = -1;
  bool get _shouldPersistStartupDigest =>
      widget.libraryStoreOverride == null && widget.albumOverride == null;

  /// 顶层多任务栏实时模糊防窥遮罩显隐态：
  /// `_privacyShieldActive` 控制不透明度（inactive/paused 时 1.0，resumed 时丝滑淡出至 0.0）；
  /// `_privacyShieldMounted` 控制节点挂载（常态 0 GPU/BackdropFilter 开销）。
  bool _privacyShieldActive = false;
  bool _privacyShieldMounted = false;
  StartupHomeDigest? _startupDigest;
  final RenderPerfTransitionObserver _transitionPerfObserver =
      RenderPerfTransitionObserver();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _introFinished = widget.skipIntro;
    _interactionStore = MemoryInteractionStore();
    _ownsLibraryStore = widget.libraryStoreOverride == null;
    _libraryStore = widget.libraryStoreOverride ?? AlbumLibraryStore();
    _ownsVaultStore = widget.vaultStoreOverride == null;
    _vaultStore = widget.vaultStoreOverride ?? VaultStore();
    _vaultStore.addListener(_onVaultPrivacyChange);
    _onVaultPrivacyChange();
    _ownsRitualsStore = widget.ritualsStoreOverride == null;
    _ritualsStore = widget.ritualsStoreOverride ?? RitualsStore();
    _ownsCoupleSpaceStore = widget.coupleSpaceStoreOverride == null;
    final bool isTabletDevice = AppWindowSpec.detectTabletFromDispatcher();
    _coupleSpaceStore =
        widget.coupleSpaceStoreOverride ??
        CoupleSpaceStore(
          enableDiskPersistence: true,
          allowPureMemoryCryptoFallback: false,
          initialFormFactor: isTabletDevice
              ? DeviceFormFactor.tablet
              : DeviceFormFactor.phone,
          initialDeviceName: isTabletDevice ? '我的平板' : '我的手机',
        );
    // 仅注册局域网直连同步通道惰性工厂：严守单人未配对 0 外联红线，
    // 绝不在启动期自动实例化或连接网络传输，已移除网盘/云端同步入口。
    _syncTransportFactories =
        Map<SyncTransportKind, CoupleSyncTransport Function()>.unmodifiable(
          <SyncTransportKind, CoupleSyncTransport Function()>{
            SyncTransportKind.lan: LanRealtimeTransport.live,
          },
        );
    _coupleLibraryBridge = CoupleLibraryBridge(
      libraryStore: _libraryStore,
      coupleSpaceStore: _coupleSpaceStore,
      interactionStore: _interactionStore,
      ritualsStore: _ritualsStore,
      pendingCoupleStateLoad: () => _coupleSpaceLoadFuture,
    );
    _interactionStore.canReadExternalVoiceReferences = () =>
        _externalVoiceReferencesReady;
    _interactionStore.externalReferencedVoiceFileNamesProvider = () => <String>{
      ..._ritualsStore.allCapsuleVoiceFileNames,
      ..._coupleSpaceStore.allReferencedExchangeVoiceFileNames,
    };
    _vaultStore.attachStores(
      libraryStore: _libraryStore,
      interactionStore: _interactionStore,
    );
    _libraryStore.attachDurableInteractionCleanup(
      _interactionStore.removePhotoInteractionsDurably,
    );
    _ritualsStore.setHiddenPhotoIdsProvider(_collectHiddenPhotoIdsForWidget);
    _ritualsStore.widgetDeliveryProvider = _resolveWidgetDelivery;
    _coupleSpaceStore.addListener(_onWidgetDeliveryChanged);
    _libraryStore.addListener(_onLibraryChangedForWidgetSync);
    _libraryStore.addLocalMutationListener(_onImportedPhotos);
    OfflineVisionService.instance.isRunningNotifier.addListener(_queueImportedPhotos);
    _interactionStore.addListener(_onSearchInteractionsChanged);
    _subscribeLaunchIntents();

    _initFuture = _loadStores();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || !mounted) return;
      _syncDeviceOrientationsFromView();
      unawaited(ShaderWarmupService.warmupAll());
    });
  }

  void _syncDeviceOrientationsFromView() {
    final Size? size = MediaQuery.maybeSizeOf(context);
    if (size != null && size.width > 0 && size.height > 0) {
      unawaited(ViewerDisplayController.syncDeviceLogicalSize(size));
      return;
    }
    unawaited(ViewerDisplayController.applyAppDefaultOrientations());
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (_disposed || !mounted) return;
    final view = View.of(context);
    if (view.physicalSize.isEmpty || view.devicePixelRatio <= 0) return;
    unawaited(ViewerDisplayController.syncDeviceLogicalSize(
      view.physicalSize / view.devicePixelRatio,
    ));
  }

  @override
  void didChangeAccessibilityFeatures() {
    super.didChangeAccessibilityFeatures();
    if (mounted && !_disposed) setState(() {});
  }

  void _subscribeLaunchIntents() {
    final overrideStream = widget.launchIntentStreamOverride;
    if (overrideStream != null) {
      _launchIntentSub = overrideStream.listen(
        _onLaunchIntentEvent,
        onError: (Object _) {},
      );
      return;
    }
    try {
      _launchIntentSub = _launchIntentsChannel.receiveBroadcastStream().listen(
        _onLaunchIntentEvent,
        onError: (Object _) {},
      );
    } catch (_) {
      // 非 Android 或测试环境无 EventChannel 实现时静默忽略。
    }
  }

  Map<String, dynamic>? _normalizeLaunchIntentPayload(Object? raw) {
    if (raw is! Map) return null;
    final normalized = <String, dynamic>{};
    for (final entry in raw.entries) {
      normalized[entry.key.toString()] = entry.value;
    }
    final type = (normalized['type'] as String?)?.trim() ?? '';
    if (type.isEmpty) return null;
    return Map<String, dynamic>.unmodifiable(normalized);
  }

  void _onLaunchIntentEvent(Object? rawEvent) {
    if (_disposed) return;
    final parsed = _normalizeLaunchIntentPayload(rawEvent);
    if (parsed == null) return;
    unawaited(_publishLaunchIntent(parsed));
  }

  Future<void> _publishLaunchIntent(Map<String, dynamic> intent) async {
    if (intent['tab'] == 'photo_back') await _coupleSpaceLoadFuture;
    if (!_disposed && !GuestShowcaseLockController.instance.locked) {
      _pendingLaunchIntent.value = intent;
    }
  }

  Future<void> _consumeInitialLaunchIntent() async {
    if (_disposed) return;
    final override = widget.initialLaunchIntentOverride;
    if (override != null) {
      final parsed = _normalizeLaunchIntentPayload(override);
      if (parsed != null) {
        await _publishLaunchIntent(parsed);
      }
      return;
    }
    try {
      final raw = await _systemUxChannel.invokeMethod<dynamic>(
        'consumePendingLaunchIntent',
      );
      if (_disposed) return;
      final parsed = _normalizeLaunchIntentPayload(raw);
      if (parsed != null) {
        await _publishLaunchIntent(parsed);
      }
    } on MissingPluginException {
      // 测试或非 Android 宿主无该通道时静默忽略。
    } on PlatformException {
      // 忽略偶发平台通道异常，不阻塞首帧。
    } catch (_) {}
  }

  void _clearPendingLaunchIntent() {
    if (_disposed) return;
    _pendingLaunchIntent.value = null;
  }

  Future<void> _runWidgetAndDigestSync() async {
    if (_disposed || _isStorageFrozen) return;
    await _ritualsStore.syncFromLibrary(_libraryStore).catchError((Object _) {});
    if (_shouldPersistStartupDigest && !_disposed && !_isStorageFrozen) {
      await StartupDigestService.save(
        _libraryStore.buildStartupDigest(),
      ).catchError((Object _) => false);
    }
  }

  Future<void> _runOfflineVisionIndexSync() async {
    if (_disposed || _isStorageFrozen) return;
    if (_dirtyVisionLibraryRevision <= _indexedVisionLibraryRevision) return;
    final int targetRev = _dirtyVisionLibraryRevision;
    final res = await OfflineVisionService.instance
        .syncSearchIndex(
          _libraryStore,
          _interactionStore,
          coupleSpaceStore: _coupleSpaceStore,
        )
        .catchError(
          (Object _) => (ok: false, indexedCount: 0, engine: 'plain'),
        );
    if (res.ok) {
      if (targetRev > _indexedVisionLibraryRevision) {
        _indexedVisionLibraryRevision = targetRev;
      }
      return;
    }
    throw StateError('OfflineVisionService.syncSearchIndex failed');
  }

  void _scheduleOrRunDeferredIo(
    String key,
    Future<void> Function() task, {
    bool retryOnFailure = false,
  }) {
    if (!ScrollAwareIoScheduler.instance.isBusy) {
      ScrollAwareIoScheduler.instance.cancel(key);
      if (retryOnFailure) {
        unawaited(
          task().catchError((Object _) {
            if (_disposed || _isStorageFrozen) return;
            ScrollAwareIoScheduler.instance.scheduleDeferred(
              key,
              task,
              settleDelay: const Duration(milliseconds: 250),
              retryOnFailure: true,
            );
          }),
        );
      } else {
        unawaited(task());
      }
      return;
    }
    ScrollAwareIoScheduler.instance.scheduleDeferred(
      key,
      task,
      settleDelay: const Duration(milliseconds: 250),
      retryOnFailure: retryOnFailure,
    );
  }

  bool _pendingVisionImport = false;

  void _onImportedPhotos(LocalLibraryMutationEvent event) {
    if (event.kind != LocalLibraryMutationKind.albumCreated &&
        event.kind != LocalLibraryMutationKind.photosAdded) {
      return;
    }
    _pendingVisionImport = true;
    _queueImportedPhotos();
  }

  void _queueImportedPhotos() {
    final service = OfflineVisionService.instance;
    if (_disposed || !_pendingVisionImport || service.isRunning) return;
    ScrollAwareIoScheduler.instance.scheduleDeferred(
      'vision_import_analysis',
      () async {
        if (_disposed || _isStorageFrozen || service.isRunning || service.isPaused) return;
        _pendingVisionImport = false;
        await service.scheduleIdleIndexing(
          _libraryStore, _interactionStore, skipEmptySync: true,
        );
      },
      settleDelay: const Duration(milliseconds: 600),
    );
  }

  bool _widgetAlbumShrank() {
    final next = {for (final album in _libraryStore.albums)
      album.albumId: album.photos.length};
    final shrank = _widgetAlbumCounts.entries.any(
      (entry) => (next[entry.key] ?? -1) < entry.value,
    );
    _widgetAlbumCounts = next;
    return shrank;
  }

  void _onLibraryChangedForWidgetSync() {
    if (_disposed || !_storesLoaded || _isStorageFrozen) return;
    final int curLibRev = _libraryStore.libraryRevision;
    final int curPrefRev = _libraryStore.preferencesRevision;
    final bool libraryChanged = curLibRev != _lastSyncedLibraryRevision;
    final bool prefsChanged = curPrefRev != _lastSyncedPreferencesRevision;
    final delivery = _resolveWidgetDelivery();
    final album = delivery == null ? null : _libraryStore.albumById(delivery.albumId);
    String? deliveryPath;
    if (delivery != null && album != null) {
      for (final photo in album.photos) {
        if (!delivery.photoIds.contains(photo.id)) continue;
        deliveryPath = PhotoImageProviders.resolveEffectivePath(photo.assetPath);
        break;
      }
    }
    final deliveryMediaChanged = deliveryPath != _lastWidgetDeliveryPath;
    _lastWidgetDeliveryPath = deliveryPath;
    if (!libraryChanged && !prefsChanged && !deliveryMediaChanged) return;
    _lastSyncedLibraryRevision = curLibRev;
    _lastSyncedPreferencesRevision = curPrefRev;
    if (libraryChanged) {
      // Privacy withdrawals must bypass ordinary scroll and import debouncing.
      if (_widgetAlbumShrank()) {
        unawaited(_ritualsStore.publishWidgetSnapshot(_libraryStore));
      }
      _dirtyVisionLibraryRevision++;
    }
    _widgetSyncDebounceTimer?.cancel();
    _widgetSyncDebounceTimer = Timer(const Duration(milliseconds: 600), () {
      _widgetSyncDebounceTimer = null;
      if (_disposed || _isStorageFrozen) return;
      _scheduleOrRunDeferredIo(
        'widget_and_digest_sync',
        _runWidgetAndDigestSync,
      );
      if (_dirtyVisionLibraryRevision > _indexedVisionLibraryRevision) {
        _scheduleOrRunDeferredIo(
          'offline_vision_index_sync',
          _runOfflineVisionIndexSync,
          retryOnFailure: true,
        );
      }
    });
  }

  void _onSearchInteractionsChanged() {
    if (_disposed || !_storesLoaded || _isStorageFrozen) return;
    _dirtyVisionLibraryRevision++;
    ScrollAwareIoScheduler.instance.scheduleDeferred(
      'offline_vision_index_sync',
      _runOfflineVisionIndexSync,
      settleDelay: const Duration(milliseconds: 600),
      retryOnFailure: true,
    );
  }

  bool _isStartupDigestEqual(StartupHomeDigest a, StartupHomeDigest b) {
    if (a.schemaVersion != b.schemaVersion ||
        a.themePackId != b.themePackId ||
        a.isDark != b.isDark ||
        a.coupleLabel != b.coupleLabel ||
        a.anniversaryDate != b.anniversaryDate ||
        a.albumCount != b.albumCount ||
        a.photoCount != b.photoCount ||
        a.cards.length != b.cards.length) {
      return false;
    }
    for (var i = 0; i < a.cards.length; i++) {
      final ca = a.cards[i];
      final cb = b.cards[i];
      if (ca.albumId != cb.albumId ||
          ca.title != cb.title ||
          ca.coverPath != cb.coverPath ||
          ca.sha256 != cb.sha256 ||
          ca.diskThumbPath != cb.diskThumbPath ||
          ca.photoCount != cb.photoCount) {
        return false;
      }
    }
    return true;
  }

  Future<void> _ensureStartupDigestUpToDate(
    Future<StartupHomeDigest?> initialDigestFuture,
  ) async {
    if (_disposed ||
        !_storesLoaded ||
        _isStorageFrozen ||
        !_shouldPersistStartupDigest ||
        _libraryStore.loadFailed) {
      return;
    }
    final StartupHomeDigest? loaded = await initialDigestFuture;
    if (_disposed || _isStorageFrozen || _libraryStore.loadFailed) return;
    final StartupHomeDigest current = _libraryStore.buildStartupDigest();
    if (loaded != null && _isStartupDigestEqual(loaded, current)) {
      return;
    }
    Future<void> writeBootstrap() async {
      if (_disposed || _isStorageFrozen || _libraryStore.loadFailed) return;
      await StartupDigestService.save(
        _libraryStore.buildStartupDigest(),
      ).catchError((Object _) => false);
    }

    _scheduleOrRunDeferredIo('startup_digest_bootstrap', writeBootstrap);
  }

  Future<void> _loadStores() async {
    final Future<StartupHomeDigest?> initialDigestFuture =
        _shouldPersistStartupDigest
        ? StartupDigestService.load().then((digest) {
            if (_disposed || !mounted || _storesLoaded || digest == null) {
              return digest;
            }
            for (final card in digest.cards) {
              final sha = card.sha256;
              final thumb = card.diskThumbPath;
              if (sha != null &&
                  sha.isNotEmpty &&
                  thumb != null &&
                  thumb.isNotEmpty) {
                PhotoImageProviders.registerDiskThumbnail(sha, thumb);
              }
            }
            setState(() => _startupDigest = digest);
            return digest;
          }).catchError((Object _) => null)
        : Future<StartupHomeDigest?>.value(null);
    unawaited(initialDigestFuture);
    unawaited(
      _vaultStore.refreshStatus().then<void>((_) {}).catchError((Object _) {}),
    );
    // 严格先等待本地三大核心仓库全部加载完毕，再异步装载双人空间快照与按需续连，
    // 既彻底消除冷启动期 CoupleSpaceStore 提前回调覆盖未加载图库的竞态，
    // 又不阻塞首帧 0 秒瞬入画廊与无原生 couple_sync 插件的测试环境。
    await Future.wait<void>(<Future<void>>[
      _interactionStore.load(),
      _libraryStore.load(initialSeedAlbum: widget.albumOverride),
      _ritualsStore.load().catchError((Object _) {}),
    ]);
    _widgetAlbumShrank();
    _lastSyncedLibraryRevision = _libraryStore.libraryRevision;
    _lastSyncedPreferencesRevision = _libraryStore.preferencesRevision;
    _storesLoaded = true;
    _coupleSpaceLoadFuture = _coupleSpaceStore
        .load()
        .then<void>((_) {
          if (_disposed || _isStorageFrozen) return;
          final DeviceFormFactor actualFormFactor =
              AppWindowSpec.detectTabletFromDispatcher()
                  ? DeviceFormFactor.tablet
                  : DeviceFormFactor.phone;
          unawaited(
            _coupleSpaceStore
                .normalizeLocalDeviceFormFactor(
                  actualFormFactor: actualFormFactor,
                )
                .catchError((Object _) => false),
          );
          if (_coupleSpaceStore.isPaired &&
              _coupleSpaceStore.activeTransport == null) {
            unawaited(
              _coupleSpaceStore
                  .autoReconnectFromSavedMeta(_syncTransportFactories)
                  .then((ok) async {
                    if (!ok &&
                        !_disposed &&
                        _coupleSpaceStore.isPaired &&
                        !_coupleSpaceStore.isOutboundSyncBlocked &&
                        _coupleSpaceStore.activeTransport == null) {
                      await _coupleSpaceStore.ensureLanListeningOrRescan();
                    }
                    return ok;
                  })
                  .catchError((Object _) => false),
            );
          }
        })
        .catchError((Object _) {});
    unawaited(_coupleSpaceLoadFuture);
    // 将桌面小组件快照同步与原生冷启动意图拉取推迟至首帧渲染完成后执行，避免与首页首帧构建争抢主线程与 Binder。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || _isStorageFrozen) return;
      unawaited(
        _coupleSpaceLoadFuture!.then((_) async {
          if (!_disposed && !_isStorageFrozen) {
            await _ritualsStore.syncFromLibrary(_libraryStore);
          }
        }).catchError((Object _) {}),
      );
      unawaited(_ensureStartupDigestUpToDate(initialDigestFuture));
      unawaited(_consumeInitialLaunchIntent());
    });
    _vaultReconcileFuture = _vaultStore
        .reconcilePendingTransfersOnStartup(
          libraryStore: _libraryStore,
          interactionStore: _interactionStore,
        )
        .catchError((Object _) {});
    unawaited(_vaultReconcileFuture);
    _scheduleStartupMaintenance();
  }

  void _scheduleStartupMaintenance() {
    if (!mounted || _disposed || _maintenanceCompleted || _maintenanceRunning) {
      return;
    }
    _maintenanceTimer?.cancel();
    _maintenanceTimer = Timer(widget.maintenanceDelay, () {
      _maintenanceTimer = null;
      unawaited(_runStartupMaintenance());
    });
  }

  bool get _externalVoiceReferencesReady =>
      mounted &&
      !_disposed &&
      !_isStorageFrozen &&
      !_ritualsStore.hasUnpersistedChanges &&
      _coupleSpaceStore.isLoaded &&
      !_coupleSpaceStore.loadFailed;

  bool get _isStorageFrozen =>
      _libraryStore.isStorageFrozen ||
      _interactionStore.isStorageFrozen ||
      _ritualsStore.isStorageFrozen ||
      _coupleSpaceStore.isStorageFrozen;

  /// 冷启动延迟 3 秒后静默执行低优先级维护队列（排他冻结期自动跳过且不锁死后续补跑）。
  Future<void> _runStartupMaintenance() async {
    if (!mounted ||
        _disposed ||
        _maintenanceCompleted ||
        _maintenanceRunning ||
        _isStorageFrozen) {
      return;
    }
    _maintenanceRunning = true;
    try {
      // 0. 严格等待暗室冷启未完成迁移事务对账与双人空间状态快照装载收尾，
      // 避免维护清理与暗室回滚并发竞态或双人空间尚未就绪时误删远端照互动与交换日记语音。
      final reconcile = _vaultReconcileFuture;
      if (reconcile != null) {
        try {
          await reconcile;
        } catch (_) {}
      }
      final coupleLoad = _coupleSpaceLoadFuture;
      if (coupleLoad != null) {
        try {
          await coupleLoad;
        } catch (_) {}
      }
      if (!mounted || _disposed || _isStorageFrozen) return;

      // 1. 按原生设备内存分档动态配置图片解码缓存上限（平板端保持至少 200MB / 400 张预算）。
      try {
        final tierInfo = await MediaImportService.instance.getDeviceMemoryTier();
        if (!mounted || _disposed) return;
        PhotoWarmupService.configureImageCacheForTier(tierInfo.tier);
        _applyTabletImageCacheBudgetIfNeeded();
      } catch (_) {}

      if (!mounted || _disposed || _isStorageFrozen) return;

      // 2. 静默清理超过 30 天宽限期的回收站到期条目。
      try {
        await _libraryStore.purgeExpiredTrashIfNeeded(
          interactionStore: _interactionStore,
        );
      } catch (_) {}

      if (!mounted || _disposed || _isStorageFrozen) return;

      // 3 & 3.5 仅在双人空间快照已完整装载且未失败时执行破坏性孤儿互动与孤儿语音 GC，
      // 防止加载失败或未就绪导致 mergeEngine 与交换日记语音白名单为空而误删数据。
      final bool coupleWhiteListTrusted =
          _coupleSpaceStore.isLoaded && !_coupleSpaceStore.loadFailed;
      if (coupleWhiteListTrusted &&
          _libraryStore.isLoaded &&
          !_libraryStore.hasUnpersistedChanges &&
          _interactionStore.isLoaded &&
          !_interactionStore.hasUnpersistedChanges) {
        // 3. 延迟孤儿互动对账（合并公开相册、回收站与双人同步引擎照片及别名白名单，防止远端照互动被误清）。
        try {
          final validPhotoIds = <String>{
            ..._libraryStore.collectAllValidPhotoIds(),
          };
          for (final record in _coupleSpaceStore.mergeEngine.photos.values) {
            validPhotoIds.add(record.photoId);
            validPhotoIds.addAll(record.aliasPhotoIds);
          }
          await _interactionStore.reconcileOrphans(validPhotoIds);
        } catch (_) {}

        if (!mounted || _disposed || _isStorageFrozen) return;
      }

      // 3.5 孤儿离线语音文件清理（合并公开照片留声、时光胶囊伴信与双人交换日记全部语音引用白名单）。
      if (_externalVoiceReferencesReady &&
          _interactionStore.isLoaded &&
          !_interactionStore.hasUnpersistedChanges) {
        try {
          final referencedVoiceFiles = <String>{
            ..._interactionStore.allVoiceFileNames,
            ..._ritualsStore.allCapsuleVoiceFileNames,
            ..._coupleSpaceStore.allReferencedExchangeVoiceFileNames,
          };
          await VoiceNoteService.instance.pruneOrphanVoiceFiles(
            referencedVoiceFiles,
          );
        } catch (_) {}
      }

      if (!mounted || _disposed || _isStorageFrozen) return;

      // 4. R1：启动维护先恢复未确认重复合并租约（若主副本失效自动修复图库回退到健康副本并落盘），
      // 再在同一共用互斥锁下执行 7 天宽限期孤儿媒体安全 GC，彻底杜绝旧照片回退副本被孤儿清理误删。
      try {
        await runLockedDuplicateMaintenanceAndOrphanPurge(
          libraryStore: _libraryStore,
          shouldContinue: () =>
              mounted &&
              !_disposed &&
              !_isStorageFrozen &&
              _libraryStore.isLoaded &&
              !_libraryStore.hasUnpersistedChanges &&
              !_ritualsStore.hasUnpersistedChanges,
          collectActiveMediaPaths: () async => <String>{
            ..._libraryStore.collectAllActiveMediaPaths(),
            ..._ritualsStore.collectAllReferencedMediaPaths(),
          },
          purgeOrphanMedia: (paths) => MediaImportService.instance
              .purgeOrphanMedia(paths, clearSearchHistory: false),
        );
      } catch (_) {}

      if (!mounted || _disposed || _isStorageFrozen) return;

      // 4.5 SLIM-02：缩略图金字塔预算驱逐（evictThumbBudget）与受严格前置守卫保护的孤儿清理（pruneThumbOrphans）。
      try {
        ({Set<String> refs, bool hasUnindexedLocalPhotos})
        collectCurrentThumbReferences() {
          var hasUnindexed = false;
          final refs = <String>{};
          void collectPhotoSha(PhotoItem photo) {
            var resolved = false;
            final rawSha = photo.sha256?.trim().toLowerCase() ?? '';
            if (rawSha.length == 64) {
              refs.add(rawSha);
              resolved = true;
            }
            final syncKey = PhotoImageProviders.extractSyncBlobKey(
              photo.assetPath,
            )?.trim().toLowerCase();
            if (syncKey != null && syncKey.length == 64) {
              refs.add(syncKey);
              resolved = true;
            }
            final trimmedPath = photo.assetPath.trim();
            if (!resolved &&
                trimmedPath.isNotEmpty &&
                !trimmedPath.startsWith('assets/')) {
              hasUnindexed = true;
            }
          }

          void collectRawSyncPath(String? rawPath) {
            if (rawPath == null || rawPath.isEmpty) return;
            final syncKey = PhotoImageProviders.extractSyncBlobKey(
              rawPath,
            )?.trim().toLowerCase();
            if (syncKey != null && syncKey.length == 64) {
              refs.add(syncKey);
            }
          }

          for (final album in _libraryStore.albums) {
            for (final photo in album.photos) {
              collectPhotoSha(photo);
            }
          }
          for (final item in _libraryStore.trashItems) {
            for (final photo in item.allPhotos) {
              collectPhotoSha(photo);
            }
          }
          for (final record in _coupleSpaceStore.mergeEngine.mediaRecords) {
            final rSha = record.sha256.trim().toLowerCase();
            if (rSha.length == 64) refs.add(rSha);
            final oHash = record.originalBlobHash.trim().toLowerCase();
            if (oHash.length == 64) refs.add(oHash);
            final tHash = record.thumbBlobHash.trim().toLowerCase();
            if (tHash.length == 64) refs.add(tHash);
            final canonicalPhotoHash =
                CoupleSpaceStore.canonicalChunkBlobHash(record.photoId);
            if (canonicalPhotoHash.length == 64) refs.add(canonicalPhotoHash);
            for (final alias in record.aliasPhotoIds) {
              final aliasHash = CoupleSpaceStore.canonicalChunkBlobHash(alias);
              if (aliasHash.length == 64) refs.add(aliasHash);
            }
          }
          for (final completion
              in _ritualsStore.bucketList.completions.values) {
            collectRawSyncPath(completion.photoPathSnapshot);
          }
          for (final capsule in _ritualsStore.timeCapsules) {
            for (final path in capsule.attachedPhotoPaths) {
              collectRawSyncPath(path);
            }
          }
          return (refs: refs, hasUnindexedLocalPhotos: hasUnindexed);
        }

        final initialSnapshot = collectCurrentThumbReferences();
        var dynamicHasUnindexed = initialSnapshot.hasUnindexedLocalPhotos;

        await MediaImportService.instance.runSafeThumbPyramidMaintenance(
          libraryLoaded: _libraryStore.isLoaded,
          libraryLoadFailed: _libraryStore.loadFailed,
          coupleSpaceLoaded: _coupleSpaceStore.isLoaded,
          coupleSpaceLoadFailed: _coupleSpaceStore.loadFailed,
          ritualsLoaded: _ritualsStore.isLoaded,
          storageFrozen: _isStorageFrozen,
          backupOrMigrationActive:
              _isStorageFrozen || MediaReferenceGuard.activeReaders.value > 0,
          hasUnindexedLocalPhotos: initialSnapshot.hasUnindexedLocalPhotos,
          collectReferencedSha256s: () {
            final latest = collectCurrentThumbReferences();
            dynamicHasUnindexed = latest.hasUnindexedLocalPhotos;
            return latest.refs;
          },
          shouldContinue: () =>
              mounted &&
              !_disposed &&
              !_isStorageFrozen &&
              MediaReferenceGuard.activeReaders.value == 0 &&
              !dynamicHasUnindexed,
        );
      } catch (_) {}

      if (!mounted || _disposed || _isStorageFrozen) return;

      // 5. Inspect unacknowledged import journals and residual staging files via
      // the detailed scan contract so corrupted journals or read errors still
      // surface a truthful retry entry without fabricating photo paths/counts.
      try {
        await scanPendingImportsForStartup(
          libraryStore: _libraryStore,
          ritualsStore: _ritualsStore,
          isStillValid: () => mounted && !_disposed && !_isStorageFrozen,
        );
      } catch (_) {}

      if (!mounted || _disposed || _isStorageFrozen) return;

      // 6. 低优重算旧版色板（paletteVersion < 2）。
      try {
        await _libraryStore.upgradeLegacyPalettes();
      } catch (_) {}

      if (!mounted || _disposed || _isStorageFrozen) return;

      // 7. 空闲期低优调度 100% 离线端侧识图与原生 SQLite WAL/FTS 检索索引（严禁触碰回收站与暗室）。
      unawaited(
        OfflineVisionService.instance
            .scheduleIdleIndexing(_libraryStore, _interactionStore)
            .catchError((Object _) {}),
      );

      if (!mounted || _disposed || _isStorageFrozen) return;

      // 8. 空闲期低优分批补读历史旧照 EXIF 经纬度（仅限公开活跃相册本地文件，严禁触碰暗室与回收站）。
      unawaited(_backfillLegacyPhotoGpsOnIdle());

      _maintenanceCompleted = true;
    } finally {
      _maintenanceRunning = false;
    }
  }

  Future<void> _backfillLegacyPhotoGpsOnIdle() async {
    if (!mounted || _disposed || _isStorageFrozen) return;
    try {
      final candidates = <String>[];
      final seen = <String>{};
      for (final entry in _libraryStore.allPhotoEntries()) {
        final photo = entry.photo;
        if (!photo.isLocalFile ||
            (photo.latitude != null && photo.longitude != null)) {
          continue;
        }
        final path = photo.assetPath.trim();
        final lower = path.toLowerCase();
        if (path.isEmpty ||
            lower.startsWith('sync://') ||
            lower.contains('private_vault') ||
            lower.contains('vault_staging') ||
            lower.endsWith('.wyv') ||
            lower.endsWith('.wyvm')) {
          continue;
        }
        if (seen.add(path)) {
          candidates.add(path);
        }
      }
      if (candidates.isEmpty) return;

      const int batchSize = 48;
      for (var i = 0; i < candidates.length; i += batchSize) {
        if (!mounted || _disposed || _isStorageFrozen) return;
        final end = (i + batchSize < candidates.length)
            ? i + batchSize
            : candidates.length;
        final batch = candidates.sublist(i, end);
        final results = await MediaImportService.instance
            .backfillPhotoGpsBatch(batch);
        if (!mounted || _disposed || _isStorageFrozen) return;
        if (results.isNotEmpty) {
          _libraryStore.applyPhotoGpsResults(results);
        }
      }
    } catch (_) {
      // 旧照 GPS 懒补读为纯增强任务，异常静默降级不影响主流程
    }
  }

  Set<String> _collectHiddenPhotoIdsForWidget() {
    if (_disposed) return const <String>{};
    final myMemberId = _coupleSpaceStore.myMemberId.trim();
    if (myMemberId.isEmpty) return const <String>{};
    final engine = _coupleSpaceStore.mergeEngine;
    final hidden = <String>{...?_coupleLibraryBridge?.hiddenForMePhotoIds};
    for (final record in engine.photos.values) {
      if (record.hiddenByMemberIds.contains(myMemberId) ||
          record.isTrashed || record.layer == SpaceIsolationLayer.surpriseDraft ||
          engine.albumForMedia(record.albumId)?.isSealedSurprise == true) {
        if (record.photoId.isNotEmpty) {
          hidden.add(record.photoId);
        }
        hidden.addAll(record.aliasPhotoIds);
      }
    }
    return hidden;
  }

  ExchangeDiaryEntry? _lastWidgetDelivery;

  ExchangeDiaryEntry? _latestWidgetDelivery() {
    final partner = _coupleSpaceStore.space.partner;
    if (!_coupleSpaceStore.isPaired || partner == null) return null;
    return _coupleSpaceStore.mergeEngine.latestWidgetDelivery(
      fromMemberId: partner.memberId,
      viewerMemberId: _coupleSpaceStore.myMemberId,
    );
  }

  ({String albumId, Set<String> photoIds, String note})? _resolveWidgetDelivery() {
    final delivery = _latestWidgetDelivery();
    if (delivery == null) return null;
    final engine = _coupleSpaceStore.mergeEngine;
    final photo = engine.photos[engine.resolveCanonicalPhotoId(delivery.photoId)];
    if (photo == null) return null;
    return (
      albumId: photo.albumId,
      photoIds: <String>{photo.photoId, ...photo.aliasPhotoIds},
      note: delivery.text,
    );
  }

  void _onWidgetDeliveryChanged() {
    if (_disposed || !_storesLoaded || _isStorageFrozen) return;
    final revision = _coupleSpaceStore.mergeEngine.stateRevision;
    if (revision != _widgetPrivacyRevision) {
      _widgetPrivacyRevision = revision;
      final excluded = _collectHiddenPhotoIdsForWidget();
      if (!setEquals(excluded, _widgetExcludedIds)) {
        _widgetExcludedIds = excluded;
        unawaited(_ritualsStore.publishWidgetSnapshot(_libraryStore));
      }
    }
    final latest = _latestWidgetDelivery();
    if (latest?.entryId == _lastWidgetDelivery?.entryId) return;
    _lastWidgetDelivery = latest;
    _scheduleOrRunDeferredIo('widget_and_digest_sync', _runWidgetAndDigestSync);
  }

  void _activatePrivacyShieldIfNeeded() {
    final bool shouldShield =
        _vaultStore.isUnlocked ||
        _vaultStore.hasTransientScreenSecure ||
        _libraryStore.privacyRecentsBlurEnabled;
    if (!shouldShield) return;
    if (!_privacyShieldMounted || !_privacyShieldActive) {
      if (mounted) {
        setState(() {
          _privacyShieldMounted = true;
          _privacyShieldActive = true;
        });
      }
    }
  }

  void _releasePrivacyShield() {
    if (!_privacyShieldActive && !_privacyShieldMounted) return;
    if (mounted) {
      final disableAnim =
          MediaQuery.maybeDisableAnimationsOf(context) ??
          PlatformDispatcher.instance.accessibilityFeatures.disableAnimations;
      setState(() {
        _privacyShieldActive = false;
        if (disableAnim) {
          // 减少动效模式下 Duration.zero 可能跳过 AnimatedOpacity.onEnd，主动卸载避免毛玻璃遮罩常驻。
          _privacyShieldMounted = false;
        }
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    RenderPerfGovernor.instance.setAppInForeground(
      state == AppLifecycleState.resumed,
    );
    switch (state) {
      case AppLifecycleState.inactive:
        // 多任务卡片/控制中心拉起瞬间立即覆膜防窥（暗室未锁定强制覆盖，普通态随开关生效），并提前发起幂等刷盘。
        _activatePrivacyShieldIfNeeded();
        _savePendingState();
        unawaited(ScrollAwareIoScheduler.instance.flushPendingNow());
      case AppLifecycleState.hidden:
        // 过渡隐藏态保持防窥覆膜并刷盘，但等待真正退至后台 paused/detached 再锁暗室以对齐原生 onStop。
        _activatePrivacyShieldIfNeeded();
        _savePendingState();
        unawaited(ScrollAwareIoScheduler.instance.flushPendingNow());
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        // 先激活防窥遮罩再暂停同步传输与暗室上锁，确保最近任务截帧不泄明文且退后台不空耗 LAN/WS。
        _activatePrivacyShieldIfNeeded();
        _savePendingState();
        unawaited(ScrollAwareIoScheduler.instance.flushPendingNow());
        unawaited(
          _coupleSpaceStore
              .pauseTransportForBackground()
              .catchError((Object _) {}),
        );
        unawaited(_vaultStore.onAppBackgrounded());
        unawaited(OfflineVisionService.instance.pause());
      case AppLifecycleState.resumed:
        _releasePrivacyShield();
        unawaited(OfflineVisionService.instance.resume());
        _queueImportedPhotos();
        unawaited(_consumeInitialLaunchIntent());
        if (_storesLoaded &&
            !_isStorageFrozen &&
            _dirtyVisionLibraryRevision > _indexedVisionLibraryRevision) {
          _scheduleOrRunDeferredIo(
            'offline_vision_index_sync',
            _runOfflineVisionIndexSync,
            retryOnFailure: true,
          );
        }
        if (_storesLoaded && !_maintenanceCompleted && !_maintenanceRunning) {
          _scheduleStartupMaintenance();
        }
        if (_storesLoaded && _coupleSpaceStore.isPaired && !_isStorageFrozen) {
          unawaited(
            _coupleSpaceStore
                .resumeTransportForForeground(_syncTransportFactories)
                .then((ok) async {
                  if (!ok &&
                      !_disposed &&
                      _coupleSpaceStore.isPaired &&
                      !_coupleSpaceStore.isOutboundSyncBlocked &&
                      _coupleSpaceStore.activeTransport == null) {
                    await _coupleSpaceStore.ensureLanListeningOrRescan();
                  }
                  return ok;
                })
                .catchError((Object _) => false),
          );
        }
    }
  }

  void _savePendingState() {
    if (_disposed || _isStorageFrozen) return;
    // A failed snapshot stays dirty so a later save can retry it.
    unawaited(_libraryStore.flushChanges().catchError((Object _) {}));
    unawaited(_interactionStore.flush());
    unawaited(_ritualsStore.flushChanges().catchError((Object _) {}));
    if (_ownsCoupleSpaceStore || _coupleSpaceStore.enableDiskPersistence) {
      unawaited(
        _coupleSpaceStore.flushChanges().catchError((Object _) => false),
      );
    }
  }

  @override
  void dispose() {
    _disposed = true;
    GalleryThemePack.highContrastEnabled = false;
    unawaited(_launchIntentSub?.cancel());
    _launchIntentSub = null;
    _pendingLaunchIntent.dispose();
    _maintenanceTimer?.cancel();
    _maintenanceTimer = null;
    _widgetSyncDebounceTimer?.cancel();
    _widgetSyncDebounceTimer = null;
    _transitionPerfObserver.dispose();
    ScrollAwareIoScheduler.instance.cancel('widget_and_digest_sync');
    ScrollAwareIoScheduler.instance.cancel('offline_vision_index_sync');
    ScrollAwareIoScheduler.instance.cancel('startup_digest_bootstrap');
    _libraryStore.removeListener(_onLibraryChangedForWidgetSync);
    _libraryStore.removeLocalMutationListener(_onImportedPhotos);
    OfflineVisionService.instance.isRunningNotifier.removeListener(_queueImportedPhotos);
    ScrollAwareIoScheduler.instance.cancel('vision_import_analysis');
    _interactionStore.removeListener(_onSearchInteractionsChanged);
    _ritualsStore.setHiddenPhotoIdsProvider(null);
    _ritualsStore.widgetDeliveryProvider = null;
    _coupleSpaceStore.removeListener(_onWidgetDeliveryChanged);
    _interactionStore.canReadExternalVoiceReferences = null;
    _interactionStore.externalReferencedVoiceFileNamesProvider = null;
    WidgetsBinding.instance.removeObserver(this);
    if (_ownsCoupleSpaceStore) {
      _coupleSpaceStore.dispose();
    }
    _coupleLibraryBridge?.dispose();
    _coupleLibraryBridge = null;
    _interactionStore.dispose();
    if (_ownsLibraryStore) {
      _libraryStore.dispose();
    }
    _vaultStore.removeListener(_onVaultPrivacyChange);
    if (_ownsVaultStore) {
      _vaultStore.dispose();
    }
    if (_ownsRitualsStore) {
      _ritualsStore.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    GalleryThemePack.highContrastEnabled =
        _libraryStore.highContrastTextEnabled ||
        (MediaQuery.maybeHighContrastOf(context) ??
            WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.highContrast);
    final Brightness platformBrightness =
        MediaQuery.maybePlatformBrightnessOf(context) ??
        PlatformDispatcher.instance.platformBrightness;
    final bool isPlatformDark = platformBrightness == Brightness.dark;
    final Color coldSplashBg =
        isPlatformDark ? kColdSplashDarkBg : kColdSplashLightBg;
    final Color coldSplashInk = isPlatformDark
        ? const Color(0xFFA6A19B)
        : const Color(0xFF78716C);

    final homeChild = FutureBuilder<void>(
      future: _initFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          final digest = _startupDigest;
          if (digest != null) {
            final digestThemeId = GalleryThemeId.values.firstWhere(
              (id) => id.name == digest.themePackId,
              orElse: () => GalleryThemeId.warmPaper,
            );
            final digestPack = GalleryThemePack.of(digestThemeId);
            return Scaffold(
              key: const Key('cold_launch_digest_preview'),
              backgroundColor: digestPack.canvasBase,
              body: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '与你同框',
                        style: ThemeTypography.titleStyle(
                          color: digestPack.textPrimary,
                          fontSize: 22,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        digest.coupleLabel,
                        style: ThemeTypography.metaStyle(
                          color: digestPack.textSecondary,
                          fontSize: 12.5,
                        ),
                      ),
                      const SizedBox(height: 16),
                      if (digest.cards.isNotEmpty)
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(22),
                            child: ColoredBox(
                              color: digestPack.cardSurface,
                              child: Image(
                                image: PhotoImageProviders.stillForTier(
                                  digest.cards.first.coverPath,
                                  tier: PhotoDecodeTier.editorialCard,
                                  logicalScreenWidth: MediaQuery.sizeOf(
                                    context,
                                  ).width,
                                  devicePixelRatio: MediaQuery.devicePixelRatioOf(
                                    context,
                                  ),
                                  diskThumbnailPath:
                                      digest.cards.first.diskThumbPath,
                                  sha256: digest.cards.first.sha256,
                                ),
                                fit: BoxFit.cover,
                                width: double.infinity,
                                errorBuilder: (context, error, stackTrace) =>
                                    const SizedBox.shrink(),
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
          return Scaffold(
            key: const Key('cold_launch_placeholder'),
            backgroundColor: coldSplashBg,
            body: Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: isPlatformDark
                      ? const Color(0xFFCFA77F)
                      : const Color(0xFF9C7B5C),
                ),
              ),
            ),
          );
        }

        if (snapshot.hasError) {
          return Scaffold(
            backgroundColor: coldSplashBg,
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '暂时无法读取影集，请重试。',
                      textAlign: TextAlign.center,
                      style: ThemeTypography.bodyStyle(
                        color: coldSplashInk,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextButton(
                      onPressed: () => setState(() {
                        _initFuture = _loadStores();
                      }),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        final reduceMotion = AppMotion.reduceMotionOf(context);
        final DateTime now = widget.nowOverride ?? DateTime.now();
        final bool isFirstInstall = !_libraryStore.hasSeenIntro;
        final bool isAnniversaryFirstToday =
            _libraryStore.shouldShowAnniversaryIntroToday(now);
        final bool shouldShowIntro =
            !widget.skipIntro &&
            !_introFinished &&
            !reduceMotion &&
            (isFirstInstall ||
                isAnniversaryFirstToday ||
                _libraryStore.alwaysShowIntroRitual);

        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            HomeShellPage(
              libraryStore: _libraryStore,
              interactionStore: _interactionStore,
              ritualsStore: _ritualsStore,
              coupleSpaceStore: _coupleSpaceStore,
              coupleLibraryBridge: _coupleLibraryBridge,
              syncTransportFactories: _syncTransportFactories,
              launchIntentListenable: _pendingLaunchIntent,
              onConsumeLaunchIntent: _clearPendingLaunchIntent,
            ),
            if (shouldShowIntro)
              IntroRitualOverlay(
                isPaired: _coupleSpaceStore.isPaired,
                coupleLabel: _libraryStore.displayProfileLabel(
                  isPaired: _coupleSpaceStore.isPaired,
                  selfNameOverride: _coupleSpaceStore.isPaired
                      ? _coupleSpaceStore.space.me?.displayName
                      : null,
                  partnerNameOverride: _coupleSpaceStore.isPaired
                      ? _coupleSpaceStore.space.partner?.displayName
                      : null,
                ),
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: _libraryStore.effectiveGalleryTheme(),
                  ambientTintEnabled: false,
                ),
                onFinished: () {
                  if (isFirstInstall) {
                    _libraryStore.markIntroSeen();
                  }
                  if (isAnniversaryFirstToday) {
                    _libraryStore.markAnniversaryIntroShownToday(now);
                  }
                  if (mounted) {
                    setState(() => _introFinished = true);
                  }
                },
              ),
          ],
        );
      },
    );

    return VaultScope(
      notifier: _vaultStore,
      child: AnimatedBuilder(
        animation: _libraryStore.themeSelectionNotifier,
        child: homeChild,
        builder: (context, child) {
          GalleryThemePack.highContrastEnabled =
              _libraryStore.highContrastTextEnabled ||
              (MediaQuery.maybeHighContrastOf(context) ??
                  WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.highContrast);
          final activePack = GalleryThemePack.of(
            _libraryStore.effectiveGalleryTheme(),
          );
          return MaterialApp(
            title: '与你同框',
            debugShowCheckedModeBanner: false,
            themeAnimationDuration: Duration.zero,
            navigatorObservers: <NavigatorObserver>[_transitionPerfObserver],
            locale: const Locale('zh', 'CN'),
            supportedLocales: const <Locale>[
              Locale('zh', 'CN'),
              Locale('en', 'US'),
            ],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: AppTheme.buildTheme(
              isLight: !activePack.isDark,
              pack: activePack,
            ),
            builder: (appCtx, appChild) {
              if (!_privacyShieldMounted) {
                return appChild ?? const SizedBox.shrink();
              }
              final reduceMotion = AppMotion.reduceMotionOf(appCtx);
              return Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  ExcludeSemantics(
                    excluding: _privacyShieldActive,
                    child: appChild ?? const SizedBox.shrink(),
                  ),
                  IgnorePointer(
                    ignoring: !_privacyShieldActive,
                    child: AnimatedOpacity(
                      key: const Key('privacy_recents_blur_overlay'),
                      duration: reduceMotion
                          ? Duration.zero
                          : AppMotion.quickSwitch,
                      curve: AppMotion.switchCurve,
                      opacity: _privacyShieldActive ? 1.0 : 0.0,
                      onEnd: () {
                        if (!_privacyShieldActive &&
                            _privacyShieldMounted &&
                            mounted) {
                          setState(() => _privacyShieldMounted = false);
                        }
                      },
                      child: _PrivacyRecentsBlurOverlay(pack: activePack),
                    ),
                  ),
                ],
              );
            },
            home: child,
          );
        },
      ),
    );
  }
}

/// 顶层多任务栏极净纯色毛玻璃品牌防窥遮罩：
/// 严守 60-30-10 纯色美学，挂在 `MaterialApp.builder` 顶层以完整覆盖首页、相册、看图与隐私暗室全路由栈。
class _PrivacyRecentsBlurOverlay extends StatelessWidget {
  const _PrivacyRecentsBlurOverlay({required this.pack});

  final GalleryThemePack pack;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: '隐私防窥遮罩已启用',
      child: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 26.0, sigmaY: 26.0),
          child: ColoredBox(
            color: pack.canvasBase.withValues(alpha: pack.isDark ? 0.90 : 0.88),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Container(
                    width: 58,
                    height: 58,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: pack.cardSurface,
                      border: Border.all(
                        color: pack.cardBorder,
                        width: pack.cardBorderWidth,
                      ),
                    ),
                    child: Icon(
                      Icons.shield_outlined,
                      size: 26,
                      color: pack.accent,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '与你同框',
                    style: ThemeTypography.titleStyle(
                      color: pack.textPrimary,
                      fontSize: 22,
                      letterSpacing: 2.2,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '隐私防窥保护中',
                    style: ThemeTypography.metaStyle(
                      color: pack.textSecondary,
                      fontSize: 12.2,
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
}
