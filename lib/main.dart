import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'models/album_model.dart';
import 'pages/home_shell_page.dart';
import 'services/album_library_store.dart';
import 'services/memory_interaction_store.dart';
import 'services/photo_warmup_service.dart';
import 'theme/app_theme.dart';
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

/// 《与你同框》V4 高定摄影画廊 × 自适应流动光影多相册主入口。
class CouplePhotoApp extends StatefulWidget {
  const CouplePhotoApp({
    super.key,
    this.albumOverride,
    this.libraryStoreOverride,
    this.skipIntro = false,
  });

  final AlbumModel? albumOverride;
  final AlbumLibraryStore? libraryStoreOverride;
  final bool skipIntro;

  @override
  State<CouplePhotoApp> createState() => _CouplePhotoAppState();
}

class _CouplePhotoAppState extends State<CouplePhotoApp> {
  late final MemoryInteractionStore _interactionStore;
  late final AlbumLibraryStore _libraryStore;
  late final bool _ownsLibraryStore;
  late final AppLifecycleListener _lifecycleListener;
  late Future<void> _initFuture;
  bool _introFinished = false;

  @override
  void initState() {
    super.initState();
    _introFinished = widget.skipIntro;
    _interactionStore = MemoryInteractionStore();
    _ownsLibraryStore = widget.libraryStoreOverride == null;
    _libraryStore = widget.libraryStoreOverride ?? AlbumLibraryStore();
    _libraryStore.attachDurableInteractionCleanup(
      _interactionStore.removePhotoInteractionsDurably,
    );

    _initFuture = _loadStores();
    _lifecycleListener = AppLifecycleListener(onHide: _savePendingState);
  }

  Future<void> _loadStores() => Future.wait<void>(<Future<void>>[
    _interactionStore.load(),
    _libraryStore.load(initialSeedAlbum: widget.albumOverride),
  ]);

  void _savePendingState() {
    // A failed snapshot stays dirty so a later save can retry it.
    unawaited(_libraryStore.flushChanges().catchError((Object _) {}));
    unawaited(_interactionStore.flush());
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    _interactionStore.dispose();
    if (_ownsLibraryStore) {
      _libraryStore.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '与你同框',
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const <Locale>[
        Locale('zh', 'CN'),
        Locale('en', 'US'),
      ],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: AppTheme.buildTheme(),
      home: FutureBuilder<void>(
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
              ),
              if (shouldShowIntro)
                IntroRitualOverlay(
                  coupleLabel: _libraryStore.coupleLabel,
                  theme: AdaptivePhotoTheme.fromGalleryTheme(
                    themeId: _libraryStore.galleryTheme,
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
      ),
    );
  }
}
