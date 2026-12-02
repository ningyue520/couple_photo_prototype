import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'models/album_model.dart';
import 'pages/album_page.dart';
import 'services/album_repository.dart';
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

/// 《与你同框》V3 流光丝绸高定画册主入口。
class CouplePhotoApp extends StatefulWidget {
  const CouplePhotoApp({
    super.key,
    this.albumOverride,
    this.skipIntro = false,
  });

  final AlbumModel? albumOverride;
  final bool skipIntro;

  @override
  State<CouplePhotoApp> createState() => _CouplePhotoAppState();
}

class _CouplePhotoAppState extends State<CouplePhotoApp> {
  late final Future<AlbumModel> _albumFuture;
  final MemoryInteractionStore _store = MemoryInteractionStore();
  bool _introFinished = false;

  @override
  void initState() {
    super.initState();
    _introFinished = widget.skipIntro;
    _store.load();
    _albumFuture = widget.albumOverride != null
        ? Future<AlbumModel>.value(widget.albumOverride)
        : const AlbumRepository().loadSeasideAlbum();
  }

  @override
  void dispose() {
    _store.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '与你同框',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.buildTheme(),
      home: FutureBuilder<AlbumModel>(
        future: _albumFuture,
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

          if (snapshot.hasError || !snapshot.hasData) {
            return Scaffold(
              backgroundColor: AppTheme.pageBg,
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    '影集暂时未能打开，请检查本地资源配置。',
                    textAlign: TextAlign.center,
                    style: AppTheme.bodyStyle.copyWith(
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ),
              ),
            );
          }

          final album = snapshot.data!;
          final reduceMotion = MediaQuery.disableAnimationsOf(context);
          return Stack(
            fit: StackFit.expand,
            children: <Widget>[
              AlbumPage(
                album: album,
                store: _store,
              ),
              if (!_introFinished && !reduceMotion)
                IntroRitualOverlay(
                  coupleLabel: album.coupleLabel,
                  onFinished: () {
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
