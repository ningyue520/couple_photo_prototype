import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'models/album_model.dart';
import 'pages/home_shell_page.dart';
import 'services/album_library_store.dart';
import 'services/media_import_service.dart';
import 'services/memory_interaction_store.dart';
import 'services/offline_vision_service.dart';
import 'services/photo_warmup_service.dart';
import 'services/rituals_store.dart';
import 'services/vault_store.dart';
import 'services/voice_note_service.dart';
import 'theme/app_theme.dart';
import 'theme/gallery_theme_pack.dart';
import 'widgets/intro_ritual_overlay.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  PhotoWarmupService.configureImageCache();
  await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
    DeviceOrientation.portraitUp,
  ]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: AppTheme.pageBg,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );
  runApp(const CouplePhotoApp());
}

/// 《与你同框》V7 高定摄影画廊 × 五维材质主题 × 真隐私暗室主入口。
class CouplePhotoApp extends StatefulWidget {
  const CouplePhotoApp({
    super.key,
    this.albumOverride,
    this.libraryStoreOverride,
    this.vaultStoreOverride,
    this.ritualsStoreOverride,
    this.skipIntro = false,
    this.maintenanceDelay = const Duration(seconds: 3),
  });

  final AlbumModel? albumOverride;
  final AlbumLibraryStore? libraryStoreOverride;
  final VaultStore? vaultStoreOverride;
  final RitualsStore? ritualsStoreOverride;
  final bool skipIntro;
  final Duration maintenanceDelay;

  @override
  State<CouplePhotoApp> createState() => _CouplePhotoAppState();
}

class _CouplePhotoAppState extends State<CouplePhotoApp>
    with WidgetsBindingObserver {
  late final MemoryInteractionStore _interactionStore;
  late final AlbumLibraryStore _libraryStore;
  late final VaultStore _vaultStore;
  late final RitualsStore _ritualsStore;
  late final bool _ownsLibraryStore;
  late final bool _ownsVaultStore;
  late final bool _ownsRitualsStore;
  late Future<void> _initFuture;
  Timer? _maintenanceTimer;
  Timer? _widgetSyncDebounceTimer;
  bool _introFinished = false;
  bool _storesLoaded = false;
  bool _maintenanceCompleted = false;
  bool _disposed = false;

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
    _ownsRitualsStore = widget.ritualsStoreOverride == null;
    _ritualsStore = widget.ritualsStoreOverride ?? RitualsStore();
    _vaultStore.attachStores(
      libraryStore: _libraryStore,
      interactionStore: _interactionStore,
    );
    _libraryStore.attachDurableInteractionCleanup(
      _interactionStore.removePhotoInteractionsDurably,
    );
    _libraryStore.addListener(_onLibraryChangedForWidgetSync);

    _initFuture = _loadStores();
  }

  void _onLibraryChangedForWidgetSync() {
    if (_disposed || !_storesLoaded || _isStorageFrozen) return;
    _widgetSyncDebounceTimer?.cancel();
    _widgetSyncDebounceTimer = Timer(const Duration(milliseconds: 600), () {
      _widgetSyncDebounceTimer = null;
      if (_disposed || _isStorageFrozen) return;
      unawaited(
        _ritualsStore.syncFromLibrary(_libraryStore).catchError((Object _) {}),
      );
      unawaited(
        OfflineVisionService.instance
            .syncSearchIndex(_libraryStore, _interactionStore)
            .catchError((Object _) => (ok: false, indexedCount: 0, engine: 'plain')),
      );
    });
  }

  Future<void> _loadStores() async {
    unawaited(
      _vaultStore.refreshStatus().then<void>((_) {}).catchError((Object _) {}),
    );
    await Future.wait<void>(<Future<void>>[
      _interactionStore.load(),
      _libraryStore.load(initialSeedAlbum: widget.albumOverride),
      _ritualsStore.load().catchError((Object _) {}),
    ]);
    _storesLoaded = true;
    // 将桌面小组件快照同步推迟至首帧渲染完成后执行，避免与首页首帧构建争抢主线程与 Binder。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || _isStorageFrozen) return;
      unawaited(
        _ritualsStore.syncFromLibrary(_libraryStore).catchError((Object _) {}),
      );
    });
    unawaited(
      _vaultStore
          .reconcilePendingTransfersOnStartup(
            libraryStore: _libraryStore,
            interactionStore: _interactionStore,
          )
          .catchError((Object _) {}),
    );
    _scheduleStartupMaintenance();
  }

  void _scheduleStartupMaintenance() {
    if (!mounted || _disposed || _maintenanceCompleted) return;
    _maintenanceTimer?.cancel();
    _maintenanceTimer = Timer(widget.maintenanceDelay, () {
      _maintenanceTimer = null;
      unawaited(_runStartupMaintenance());
    });
  }

  bool get _isStorageFrozen =>
      _libraryStore.isStorageFrozen ||
      _interactionStore.isStorageFrozen ||
      _ritualsStore.isStorageFrozen;

  /// 冷启动延迟 3 秒后静默执行低优先级维护队列（排他冻结期自动跳过）。
  Future<void> _runStartupMaintenance() async {
    if (!mounted || _disposed || _maintenanceCompleted || _isStorageFrozen) {
      return;
    }
    _maintenanceCompleted = true;

    // 1. 按原生设备内存分档动态配置图片解码缓存上限。
    try {
      final tierInfo = await MediaImportService.instance.getDeviceMemoryTier();
      if (!mounted || _disposed) return;
      PhotoWarmupService.configureImageCacheForTier(tierInfo.tier);
    } catch (_) {}

    if (!mounted || _disposed || _isStorageFrozen) return;

    // 2. 静默清理超过 30 天宽限期的回收站到期条目。
    try {
      await _libraryStore.purgeExpiredTrashIfNeeded(
        interactionStore: _interactionStore,
      );
    } catch (_) {}

    if (!mounted || _disposed || _isStorageFrozen) return;

    // 3. 延迟孤儿互动对账（完整保留公开相册与回收站内的心动及短句）。
    try {
      final validPhotoIds = _libraryStore.collectAllValidPhotoIds();
      await _interactionStore.reconcileOrphans(validPhotoIds);
    } catch (_) {}

    if (!mounted || _disposed || _isStorageFrozen) return;

    // 3.5 孤儿离线语音文件清理（合并公开照片留声与时光胶囊伴信语音引用白名单）。
    try {
      final referencedVoiceFiles = <String>{
        ..._interactionStore.allVoiceFileNames,
        ..._ritualsStore.allCapsuleVoiceFileNames,
      };
      await VoiceNoteService.instance.pruneOrphanVoiceFiles(
        referencedVoiceFiles,
      );
    } catch (_) {}

    if (!mounted || _disposed || _isStorageFrozen) return;

    // 4. 7 天宽限期孤儿媒体文件安全 GC（合并时光胶囊附图白名单，防止伴侣寄来的胶囊附图被误删）。
    try {
      final activeMediaPaths = <String>{
        ..._libraryStore.collectAllActiveMediaPaths(),
        ..._ritualsStore.collectAllReferencedMediaPaths(),
      };
      await MediaImportService.instance.purgeOrphanMedia(activeMediaPaths);
    } catch (_) {}

    if (!mounted || _disposed || _isStorageFrozen) return;

    // 5. 静默检查未认领导入批次（listPendingImports）与临时暂存残余（getPendingImportFiles），
    // 汇总写入 notifier 供首页轻提示恢复或清理。
    try {
      final activeMediaPaths = <String>{
        ..._libraryStore.collectAllActiveMediaPaths(),
        ..._ritualsStore.collectAllReferencedMediaPaths(),
      };
      final pendingPaths = <String>{};
      try {
        final pendingBatches = await MediaImportService.instance
            .listPendingImports();
        for (final batch in pendingBatches) {
          for (final photo in batch.photos) {
            final path = photo.path.trim();
            if (path.isNotEmpty && !activeMediaPaths.contains(path)) {
              pendingPaths.add(path);
            }
          }
        }
      } catch (_) {}
      final stagedFiles = await MediaImportService.instance
          .getPendingImportFiles();
      for (final file in stagedFiles) {
        final path = file.trim();
        if (path.isNotEmpty) {
          pendingPaths.add(path);
        }
      }
      if (mounted && !_disposed && pendingPaths.isNotEmpty) {
        _libraryStore.pendingImportFilesNotifier.value =
            List<String>.unmodifiable(pendingPaths);
      }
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
            lower.contains('private_vault') ||
            lower.endsWith('.wyv')) {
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

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _savePendingState();
        unawaited(_vaultStore.onAppBackgrounded());
        unawaited(OfflineVisionService.instance.pause());
      case AppLifecycleState.inactive:
        break;
      case AppLifecycleState.resumed:
        unawaited(OfflineVisionService.instance.resume());
        break;
    }
  }

  void _savePendingState() {
    // A failed snapshot stays dirty so a later save can retry it.
    unawaited(_libraryStore.flushChanges().catchError((Object _) {}));
    unawaited(_interactionStore.flush());
    unawaited(_ritualsStore.flushChanges().catchError((Object _) {}));
  }

  @override
  void dispose() {
    _disposed = true;
    _maintenanceTimer?.cancel();
    _maintenanceTimer = null;
    _widgetSyncDebounceTimer?.cancel();
    _widgetSyncDebounceTimer = null;
    _libraryStore.removeListener(_onLibraryChangedForWidgetSync);
    WidgetsBinding.instance.removeObserver(this);
    _interactionStore.dispose();
    if (_ownsLibraryStore) {
      _libraryStore.dispose();
    }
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
    final homeChild = FutureBuilder<void>(
      future: _initFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            backgroundColor: AppTheme.pageBg,
            body: Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppTheme.accentGold,
                ),
              ),
            ),
          );
        }

        if (snapshot.hasError) {
          return Scaffold(
            backgroundColor: AppTheme.pageBg,
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '暂时无法读取影集，请重试。',
                      textAlign: TextAlign.center,
                      style: AppTheme.bodyStyle.copyWith(
                        color: AppTheme.textSecondary,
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

        final reduceMotion = MediaQuery.disableAnimationsOf(context);
        final shouldShowIntro =
            !_introFinished && !_libraryStore.hasSeenIntro && !reduceMotion;

        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            HomeShellPage(
              libraryStore: _libraryStore,
              interactionStore: _interactionStore,
              ritualsStore: _ritualsStore,
            ),
            if (shouldShowIntro)
              IntroRitualOverlay(
                coupleLabel: _libraryStore.coupleLabel,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: _libraryStore.effectiveGalleryTheme(),
                  ambientTintEnabled: false,
                ),
                onFinished: () {
                  _libraryStore.markIntroSeen();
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
        animation: _libraryStore,
        child: homeChild,
        builder: (context, child) {
          final activePack = GalleryThemePack.of(
            _libraryStore.effectiveGalleryTheme(),
          );
          return MaterialApp(
            title: '与你同框',
            debugShowCheckedModeBanner: false,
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
            home: child,
          );
        },
      ),
    );
  }
}
